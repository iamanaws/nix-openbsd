usage='Usage: prepare-release [FLAKE] [-o PATH] [--upload]'
flake=
out=result-release
upload=false
while (( $# )); do
    case "$1" in
        --help|-h) echo "$usage"; exit 0 ;;
        --upload) upload=true ;;
        --out-link|-o) out=${2:?missing output path}; shift ;;
        -*) echo "$usage" >&2; exit 2 ;;
        *) if [[ -n $flake ]]; then echo "$usage" >&2; exit 2; fi; flake=$1 ;;
    esac
    shift
done
if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
    echo "Release preparation requires amd64 Linux with KVM." >&2
    exit 1
fi

work=$(mktemp -d /tmp/nix-openbsd-release.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
url=$(nix flake metadata --accept-flake-config --json "${flake:-.}" | jq -r .url)
if "$upload" && [[ $url == path:* || $url == git+file:* ]]; then
    echo "Use a published flake reference with --upload." >&2
    exit 2
fi

bundle=(--impure --accept-flake-config -f "${project:?}/tools/cache-bundle.nix")
ref=$(nix eval "${bundle[@]}" --argstr flakeRef "$url" --raw reference)
nix derivation show --accept-flake-config --recursive "$ref#packages.x86_64-openbsd.native-system" > "$work/graph"
build=(nix build "${bundle[@]}" --argstr flakeRef "$ref" --argstr graphFile "$work/graph" release -o "$work/release")
if ! "${build[@]}" 2>&1 | tee "$work/build.log" >&2; then
    grep -Fq "Required system: 'x86_64-openbsd'" "$work/build.log" || exit 1
    nix run --accept-flake-config "$ref#with-builder" -- "${build[@]}"
fi
release=$(realpath "$work/release")
python3 "$project/tests/cache/check.py" "$ref" --release-bundle "$release" --local

cache="file://$work/cache"
compressionLevel=12
nix key generate-secret --key-name release-test-1 > "$work/key"
key=$(nix key convert-secret-to-public < "$work/key")
nix copy --to "$cache?compression=zstd&compression-level=$compressionLevel&secret-key=$work/key" "$release"
nix-store -qR "$release" | sort > "$work/expected"
nix path-info --store "$cache" --recursive "$release" | sort | diff "$work/expected" -
nix store verify --store "$cache" --recursive --trusted-public-keys "$key" --sigs-needed 1 "$release"

baseline=$(nix flake metadata --accept-flake-config --json --inputs-from "$ref" builderBase | jq -r .url)
python3 "$project/tests/cache/upgrade.py" "$baseline" "$ref" --cache "$work/cache" --public-key "$key"
nix build -o "$out" "$release"
if "$upload"; then
    cachix push --compression-method zstd --compression-level "$compressionLevel" nix-openbsd "$release"
    python3 "$project/tests/cache/check.py" "$url" --release-bundle "$release"
fi
printf 'Release bundle: %s\nPackage bundle: %s/packages\nToolchain bundle: %s/toolchains\n' "$out" "$out" "$out"
