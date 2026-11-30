set -eu
usage() {
    echo "Usage: build-image [--flake FLAKE#HOST | --file configuration.nix]" >&2
}
case "$#:${1-}" in
    1:--help|1:-h) usage; exit 0 ;;
    0:) set -- --file /etc/nixos/configuration.nix ;;
    1:*) set -- --flake "$1" ;;
esac
if [ "$#" -ne 2 ]; then usage; exit 1; fi
case "$1" in
    --file)
        file=$(realpath -- "$2")
        exec nix-build @expression@ --argstr configuration "$file"
        ;;
    --flake)
        case "$2" in *'#'?*) ;; *) usage; exit 1 ;; esac
        ref=${2%#*}
        url=$(nix flake metadata --no-write-lock-file --json "${ref:-.}" | jq -er .url)
        exec nix-build @expression@ --argstr hostFlake "$url" --argstr hostName "${2##*#}"
        ;;
    *) usage; exit 1 ;;
esac
