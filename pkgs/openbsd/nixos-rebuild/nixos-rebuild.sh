#!@runtimeShell@
export PATH=@path@:$PATH
profile=/nix/var/nix/profiles/system
system_expression=@systemExpression@

set -euo pipefail
usage() {
    cat >&2 <<'USAGE'
Usage: nixos-rebuild {build|dry-activate|test|switch|boot} [--file configuration.nix | --flake PATH#NAME]
       nixos-rebuild {dry-activate|test|switch|boot} --store-path SYSTEM
       nixos-rebuild {switch|boot} --rollback
       nixos-rebuild list-generations
USAGE
    exit "${1:-1}"
}
action=
mode=
reference=
while test "$#" -gt 0; do
    case "$1" in
        build|dry-activate|test|switch|boot|list-generations|list)
            test -z "$action" || usage
            action=$1
            if test "$action" = list; then action=list-generations; fi
            shift
            ;;
        --file|--flake|--store-path)
            test -z "$mode" && test "$#" -ge 2 || usage
            mode=$1
            reference=$2
            test -n "$reference" || usage
            shift 2
            ;;
        --rollback)
            test -z "$mode" || usage
            mode=$1
            shift
            ;;
        -h|--help) usage 0 ;;
        *) usage ;;
    esac
done
if test "$action" = list-generations; then
    test -z "$mode" || usage
    exec nix-env --profile "$profile" --list-generations
fi
case "$action" in
    build) [[ "$mode" != --rollback && "$mode" != --store-path ]] || usage ;;
    dry-activate|test) [[ "$mode" != --rollback ]] || usage ;;
    switch|boot) ;;
    *) usage ;;
esac
if test "$action" != build && test "$(id -u)" != 0; then
    echo "Run activation as root, or use 'build' to build without activating." >&2
    exit 1
fi
if test "$action" != build && ! test -d /boot/nixos; then
    echo "Missing /boot/nixos; a managed installation is required." >&2
    exit 1
fi
if test "$mode" = --rollback; then
    nix-env --profile "$profile" --rollback
    target=$(readlink -f "$profile")
elif test "$mode" = --store-path; then
    target=$(realpath -- "$reference")
elif test "$mode" = --flake; then
    case "$reference" in *\#?*) ;; *) usage ;; esac
    flake=${reference%#*}
    name=${reference##*#}
    [[ "$name" =~ ^[a-zA-Z0-9_-]+$ ]] || usage
    nix build --out-link result-system "$flake#nixosConfigurations.$name.config.system.build.toplevel"
    target=$(readlink -f result-system)
else
    configuration=${reference:-/etc/nixos/configuration.nix}
    test -f "$configuration" || { echo "Configuration file not found: $configuration" >&2; exit 1; }
    nix-build "$system_expression" --out-link result-system --argstr configuration "$(realpath -- "$configuration")" >/dev/null
    target=$(readlink -f result-system)
fi
if test "$action" = build; then
    echo "$target"
    exit 0
fi
if [[ "$target" != /nix/store/* ]] || ! test -x "$target/bin/switch-to-configuration" ||
   ! test -f "$target/kernel" || ! test -x "$target/bin/activate-init-native" ||
   ! test "$(cat "$target/system")" = x86_64-openbsd; then
    echo "Invalid OpenBSD system: $target" >&2
    exit 1
fi
if [[ "$action" = boot || "$action" = switch ]] && test "$mode" != --rollback; then
    # Preserve the running generation on images that predate the system profile.
    if ! test -e "$profile"; then
        current=$(readlink -f /run/current-system)
        test -f "$current/system" || { echo "Cannot identify the running system." >&2; exit 1; }
        nix-env --profile "$profile" --set "$current"
    fi
    nix-env --profile "$profile" --set "$target"
fi
exec "$target/bin/switch-to-configuration" "$action"
