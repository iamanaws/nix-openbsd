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
       --build-host [USER@]HOST    Build over SSH
       --target-host [USER@]HOST   Copy to the target and run the action there
       --sudo                     Use doas for remote activation
USAGE
    exit "${1:-1}"
}
build_host=
target_host=
elevate=()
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
        --build-host|--target-host)
            test "$#" -ge 2 || usage
            [[ "$2" =~ ^([a-zA-Z0-9_][a-zA-Z0-9_.-]*@)?[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || usage
            if test "$1" = --build-host; then build_host=$2; else target_host=$2; fi
            shift 2
            ;;
        --sudo|--use-remote-sudo) elevate=(doas); shift ;;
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
test -n "$target_host" || test "${#elevate[@]}" = 0 || usage
case "$action" in
    list-generations) test -z "$mode" && test -z "$build_host" || usage ;;
    build|build-image) [[ "$mode" != --rollback && "$mode" != --store-path ]] || usage ;;
    dry-activate|test) [[ "$mode" != --rollback ]] || usage ;;
    switch|boot) ;;
    *) usage ;;
esac
if [[ "$mode" = --rollback || "$mode" = --store-path ]]; then test -z "$build_host" || usage; fi

read -r -a ssh_opts <<< "${NIX_SSHOPTS:-}"
remote() {
    local host=$1 arg command=
    shift
    # ssh passes one command string to the remote login shell.
    for arg do
        command+=" '${arg//\'/\'\\\'\'}'"
    done
    ssh "${ssh_opts[@]}" -- "$host" "$command"
}

target_rebuild() {
    local -a ssh_opts=("${ssh_opts[@]}")
    if [[ "${#elevate[@]}" -gt 0 && -t 0 ]]; then ssh_opts+=(-t); fi
    remote "$target_host" "${elevate[@]}" /run/current-system/sw/bin/nixos-rebuild "$@"
}

if test "$action" = list-generations; then
    if test -n "$target_host"; then target_rebuild "$action"; exit; fi
    exec nix-env --profile "$profile" --list-generations
fi
if [[ "$mode" = --rollback && -n "$target_host" ]]; then
    target_rebuild "$action" --rollback
    exit
fi
local_dir=
build_dir=
link=result
installable=
attribute=toplevel
args=()
case "$action" in
    build-image)
        test -z "$target_host" || usage
        if test -z "$variant"; then echo raw-installer; exit 0; fi
        attribute=images.$variant
        host_system=@hostSystem@
        case "$host_system" in
            aarch64-linux|aarch64-darwin)
                system_expression=@installerExpression@
                args=(--argstr system "$host_system")
                ;;
            *) args=(--argstr imageVariant "$variant") ;;
        esac
        ;;
    build) ;;
    *)
        if [[ -z "$target_host" && $(id -u) != 0 ]]; then
            echo "Run activation as root, or use 'build' to build without activating." >&2
            exit 1
        elif [[ -z "$target_host" && ! -d /boot/nixos ]]; then
            echo "Missing /boot/nixos; a managed installation is required." >&2
            exit 1
        fi
        ;;
esac
if [[ "$action" != build-image && "$mode" != --rollback && "$mode" != --store-path ]]; then
    echo "building the system configuration..." >&2
fi
if test "$mode" = --rollback; then
    # Identify the previous generation before changing the profile or running its tools.
    generations=$(nix-env --profile "$profile" --list-generations)
    previous=
    selected=
    while read -r number _ _ selected; do
        if [[ "$selected" == "(current)" ]]; then break; fi
        previous=$number
    done <<< "$generations"
    if [[ "$selected" != "(current)" || ! "$previous" =~ ^[0-9]+$ ]]; then
        echo "No previous system generation." >&2
        exit 1
    fi
    target=$(readlink -f "$profile-$previous-link")
elif test "$mode" = --store-path; then
    target=$(realpath -- "$reference")
else
    if test "$mode" = --flake; then
        case "$reference" in *\#?*) ;; *) usage ;; esac
        flake=${reference%#*}
        name=${reference##*#}
        [[ "$name" =~ ^[a-zA-Z0-9_-]+$ ]] || usage
        if [[ "$system_expression" = @installerExpression@ ]]; then
            url=$(nix flake metadata --no-write-lock-file --json "${flake:-.}" | jq -er .url)
            args+=(--argstr hostFlake "$url" --argstr hostName "$name")
        else
            installable="$flake#nixosConfigurations.$name.config.system.build.$attribute"
        fi
    else
        configuration=${reference:-/etc/nixos/configuration.nix}
        test -f "$configuration" || { echo "Configuration file not found: $configuration" >&2; exit 1; }
        args+=(--argstr configuration "$(realpath -- "$configuration")")
    fi

    cleanup_build() {
        if [[ -n "$local_dir" ]]; then rm -f "$local_dir/result"; rmdir "$local_dir"; fi
        if [[ -n "$build_dir" ]]; then
            remote "$build_host" rm -f "$build_dir/result" && remote "$build_host" rmdir "$build_dir"
        fi
    }
    trap cleanup_build EXIT
    if [[ "$action" != build && "$action" != build-image && ( -z "$build_host" || -z "$target_host" ) ]]; then
        local_dir=$(mktemp -d "${TMPDIR:-/tmp}/nixos-rebuild.XXXXXXXX")
        link=$local_dir/result
    fi

    if test -n "$build_host"; then
        if test -n "$installable"; then
            drv=$(nix eval --raw "$installable.drvPath")
        else
            drv=$(nix-instantiate "$system_expression" "${args[@]}")
        fi
        nix-copy-closure --to "$build_host" "$drv"
        build_dir=$(remote "$build_host" mktemp -d /tmp/nixos-rebuild.XXXXXXXX)
        # Keep the output rooted until the destination has received it.
        remote "$build_host" nix-store --realise "$drv" --add-root "$build_dir/result" >/dev/null
        target=$(remote "$build_host" readlink -f "$build_dir/result")
    else
        if test -n "$installable"; then
            target=$(nix build --out-link "$link" --print-out-paths "$installable")
        else
            target=$(nix-build "$system_expression" --out-link "$link" "${args[@]}")
        fi
    fi
fi

if test "$build_host" != "$target_host"; then
    [[ "$target" = /nix/store/* ]] || { echo "Invalid store path: $target" >&2; exit 1; }
    if test -z "$target_host"; then
        nix-copy-closure --from "$build_host" "$target"
        nix-store --realise "$target" --add-root "$link" --indirect >/dev/null
    elif test -z "$build_host"; then
        nix-copy-closure --to "$target_host" "$target"
    else
        nix copy --from "ssh://$build_host" --to "ssh://$target_host" "$target"
    fi
fi
if [[ -n "$target_host" && "$action" != build ]]; then
    target_rebuild "$action" --store-path "$target"
    exit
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
booted=$(readlink -f /run/booted-system)
if [[ "$(cat "$booted/system")" != x86_64-openbsd ]]; then
    echo "Local activation requires a booted OpenBSD system." >&2
    exit 1
fi
activate=("$target/bin/switch-to-configuration" "$action")
if test "$action" = boot; then
    # The target userland may require system calls absent from the running kernel.
    activate=("$booted/bin/switch-to-configuration" boot "$target")
    if [[ ! -x "${activate[0]}" ]]; then
        echo "The booted generation has no activation program." >&2
        exit 1
    fi
else
    running_release=$(<"$booted/openbsd-version")
    target_release=$(<"$target/openbsd-version")
    if [[ "$running_release" != "$target_release" ]]; then
        echo "Changing OpenBSD from $running_release to $target_release requires 'nixos-rebuild boot' and a reboot." >&2
        exit 1
    fi
fi
if [[ "$mode" == --rollback ]]; then
    nix-env --profile "$profile" --switch-generation "$previous"
elif [[ "$action" = boot || "$action" = switch ]]; then
    # Preserve the running generation on images that predate the system profile.
    if ! test -e "$profile"; then
        current=$(readlink -f /run/current-system)
        test -f "$current/system" || { echo "Cannot identify the running system." >&2; exit 1; }
        nix-env --profile "$profile" --set "$current"
    fi
    nix-env --profile "$profile" --set "$target"
fi
"${activate[@]}"
printf 'Done. The new configuration is ' >&2
echo "$target"
