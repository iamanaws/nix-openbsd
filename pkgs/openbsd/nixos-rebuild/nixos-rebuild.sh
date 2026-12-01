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
       nixos-rebuild build-image [--image-variant raw-installer] [--file FILE | --flake PATH#NAME]
       nixos-rebuild list-generations
USAGE
    exit "${1:-1}"
}
variant=
action=
mode=
reference=
while test "$#" -gt 0; do
    case "$1" in
        build|build-image|dry-activate|test|switch|boot|list-generations|list)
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
        --image-variant)
            test -z "$variant" && test "$#" -ge 2 && test "$2" = raw-installer || usage
            variant=$2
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
test -z "$variant" || test "$action" = build-image || usage
if test "$action" = list-generations; then
    test -z "$mode" || usage
    exec nix-env --profile "$profile" --list-generations
fi
case "$action" in
    build|build-image) [[ "$mode" != --rollback && "$mode" != --store-path ]] || usage ;;
    dry-activate|test) [[ "$mode" != --rollback ]] || usage ;;
    switch|boot) ;;
    *) usage ;;
esac
link=result
attribute=toplevel
args=()
case "$action" in
    build-image)
        if test -z "$variant"; then echo raw-installer; exit 0; fi
        attribute=images.$variant
        args=(--argstr imageVariant "$variant")
        ;;
    build) ;;
    *)
        if test "$(id -u)" != 0; then
            echo "Run activation as root, or use 'build' to build without activating." >&2
            exit 1
        fi
        if ! test -d /boot/nixos; then
            echo "Missing /boot/nixos; a managed installation is required." >&2
            exit 1
        fi
        ;;
esac
if [[ "$action" != build-image && "$mode" != --rollback && "$mode" != --store-path ]]; then
    echo "building the system configuration..." >&2
fi
if [[ "$action" != build && "$action" != build-image && "$mode" != --rollback && "$mode" != --store-path ]]; then
    local_dir=$(mktemp -d "${TMPDIR:-/tmp}/nixos-rebuild.XXXXXXXX")
    link=$local_dir/result
    trap 'rm -f "$link"; rmdir "$local_dir"' EXIT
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
    target=$(nix build --out-link "$link" --print-out-paths "$flake#nixosConfigurations.$name.config.system.build.$attribute")
else
    configuration=${reference:-/etc/nixos/configuration.nix}
    test -f "$configuration" || { echo "Configuration file not found: $configuration" >&2; exit 1; }
    nix-build "$system_expression" --out-link "$link" "${args[@]}" --argstr configuration "$(realpath -- "$configuration")" >/dev/null
    target=$(readlink -f "$link")
fi
if [[ "$action" = build-image ]]; then
    echo "$target"
    exit 0
fi
if test "$action" = build; then
    printf 'Done. The new configuration is ' >&2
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
"$target/bin/switch-to-configuration" "$action"
printf 'Done. The new configuration is ' >&2
echo "$target"
