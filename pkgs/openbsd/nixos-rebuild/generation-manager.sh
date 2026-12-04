#!@runtimeShell@
source @live@
source @runtimeState@
export PATH=@path@

# Activate this OpenBSD generation and write its boot entries.
set -euo pipefail
umask 022
profile=/nix/var/nix/profiles/system
boot=/boot/nixos

die() { echo "switch-to-configuration: $*" >&2; exit 1; }
if [[ $# == 2 && $1 == boot ]]; then
    target=$(realpath -- "$2")
elif [[ $# == 1 ]]; then
    target=$(readlink -f "$(dirname "$0")/..")
else
    die "expected one activation action"
fi
action=$1
case "$action" in
    boot|test|switch|dry-activate) ;;
    *) die "unknown activation action: $action" ;;
esac
test "$(id -u)" = 0 || die "run as root"
test -d "$boot" || die "missing $boot; a managed installation is required"
mkdir -p /run /nix/var/nix/gcroots
mkdir /run/openbsd-system.lock || die "another operation is running"
temporary=
transaction_roots=
recording=false
record() {
    if $recording; then
        printf '%s %s: %s\n' "$(date -u +%FT%TZ)" "$action" "$*" >> /var/log/openbsd-system.log
    fi
}
cleanup() {
    status=$?
    trap - EXIT
    set +e
    if ${live_started:-false} && ! ${live_done:-false}; then
        live_recover || status=1
    fi
    record "finished with status $status"
    if test -n "$transaction_roots"; then
        for root in "$transaction_roots"/*; do
            if test -L "$root"; then rm "$root"; fi
        done
        rmdir "$transaction_roots"
    fi
    if test -n "$temporary" && test -e "$temporary"; then rm "$temporary"; fi
    rmdir /run/openbsd-system.lock
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

case "$target" in /nix/store/*) ;; *) die "target must be a system in the Nix store" ;; esac
test "$(cat "$target/system")" = x86_64-openbsd || die "target is not an x86_64-openbsd system"
test -f "$target/kernel" && test -x "$target/bin/activate-init-native" || die "target is not bootable"
# A temporary running generation may have no profile link. Keep both sides alive
# while activation changes /run/current-system and while recovery is possible.
transaction_roots=$(mktemp -d /nix/var/nix/gcroots/openbsd-system.XXXXXXXX)
nix-store --add-root "$transaction_roots/current" --realise "$(readlink -f /run/current-system)" >/dev/null
nix-store --add-root "$transaction_roots/target" --realise "$target" >/dev/null
nix-store --query --requisites "$target" | xargs -r nix-store --check-validity

if test "$action" = dry-activate; then
    live_prepare
    exit 0
fi
mkdir -p /var/log
recording=true
record "target $target; running $(readlink -f /run/current-system)"
if test "$action" = test; then
    live_prepare
    live_apply
    live_done=true
    exit 0
fi

# Protect the boot default even if profile selection is interrupted or generations are pruned.
while read -r command setting value; do
    if test "$command $setting" = 'set image'; then
        selected=${value%/kernel}
        test -f "$selected/system" || die "invalid existing boot default"
        ln -sfn "$selected" /nix/var/nix/gcroots/boot-default
    fi
done < "$boot/default.conf"

write_entry() {
    local console=com0
    if test -f "$1/openbsd-system.json"; then
        console=$(jq -r '.boot.console // "com0"' "$1/openbsd-system.json") || return 1
    fi
    case "$console" in pc0|com0) ;; *) echo "invalid boot console for $1" >&2; return 1 ;; esac
    printf '# system: %s\nset tty %s\nset image %s/kernel\nset init %s/bin/activate-init-native\n' "$1" "$console" "$1" "$1"
}
# Stage boot files on the same filesystem so replacing the default is atomic.
temporary=$(mktemp "$boot/.default.XXXXXXXX")
write_entry "$target" > "$temporary"
chmod 644 "$temporary"

if test "$action" = switch; then
    live_prepare
    live_apply
fi

for link in "$profile"-*-link; do
    test -e "$link" || continue
    number=${link#"$profile"-}; number=${number%-link}
    case "$number" in ''|*[!0-9]*) continue ;; esac
    entry=$(readlink -f "$link")
    # A retained generation with invalid boot metadata must not block rollback.
    if contents=$(write_entry "$entry"); then
        printf '%s\n' "$contents" > "$boot/$number.conf"
    else
        echo "Skipping boot entry for generation $number." >&2
        rm -f "$boot/$number.conf"
    fi
done
sync
record "selecting boot default $target"
mv -T "$temporary" "$boot/default.conf"
live_done=true
ln -sfn "$target" /nix/var/nix/gcroots/boot-default
sync
if test "$action" = switch && test -n "$reboot_changes"; then
    echo "warning: reboot required ($reboot_changes)" >&2
fi
