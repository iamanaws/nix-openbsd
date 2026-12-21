set -euo pipefail

if [[ -n ${NATIVE_NIX_BIN:-} ]]; then
    export PATH="$NATIVE_NIX_BIN:$PATH"
    test "$(command -v nix)" = "$NATIVE_NIX_BIN/nix"
fi

build_args=(--max-jobs 1 --cores "$NATIVE_BUILD_CORES" --option substitute true --option fallback true)
recipe_args=(
    --argstr environment "$NATIVE_ENVIRONMENT"
    --argstr packageSetSource "$NATIVE_PACKAGES"
    --argstr consumerSource "$NATIVE_CONSUMER"
    --argstr nixbsdSource "$NATIVE_NIXBSD"
    --argstr nixPackageSource "$(dirname "$NATIVE_PACKAGES")/native-nix.nix"
)
export NIX_REMOTE=daemon

build_recipe() {
    nix-build "$NATIVE_RECIPE" "${recipe_args[@]}" --argstr nonce "$1" -A "$1" \
        --no-out-link --keep-failed "${build_args[@]}" "${@:2}"
}

if [[ ${1:-} == --all ]]; then
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    # Keep every compiler output, including development headers, for reuse on the host.
    build_recipe toolchainChecks -A toolchainOutputs > "$work/roots"
    build_recipe cxxChecks >> "$work/roots"
    native_nix=$(build_recipe nativeNix --show-trace)
    echo "$native_nix" >> "$work/roots"
    "$0" --nix-checks "$native_nix"
    "$native_nix/bin/nix" --extra-experimental-features 'nix-command flakes' \
        build --accept-flake-config --impure --no-link --print-out-paths \
        --max-jobs 1 --cores "$NATIVE_BUILD_CORES" --keep-failed -L \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.packages" \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.libevent" \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.cffi-callbacks" \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.sqlite-utils" \
        "$NATIVE_PROJECT#native-system" >> "$work/roots"
    consumer=$("$native_nix/bin/nix" --extra-experimental-features 'nix-command flakes' \
        eval --accept-flake-config --raw "$NATIVE_PROJECT#checks.x86_64-openbsd.packages.outPath")
    su -l bestie -c "timeout 30 $consumer/test-tmux"
    sort -u "$work/roots" -o "$work/roots"
    cat "$work/roots"
    if [[ -n ${NATIVE_EXPORT_URL:-} ]]; then
        bash "$NATIVE_PROJECT/tests/export.sh" "$NATIVE_EXPORT_URL" "$work/roots"
    fi
    echo 'OpenBSD native validation passed'
    exit
fi

if [[ ${1:-} == --nix-checks ]]; then
    exec bash "$(dirname "$NATIVE_RECIPE")/nix-checks.sh" "$2" "$0"
fi

case ${1:-} in
    --prepare-only)
        exec nix-instantiate "$NATIVE_RECIPE" "${recipe_args[@]}" --argstr nonce prepare \
            -A pkgs.hello.drvPath --eval --strict ;;
    --cxx) build_recipe cxxChecks; exit ;;
    --toolchain) build_recipe toolchainChecks; exit ;;
    --nix)
        output=$(build_recipe nativeNix --show-trace)
        echo "$output"
        exec bash "$(dirname "$NATIVE_RECIPE")/nix-checks.sh" "$output" "$0"
        ;;
esac

if [[ ${1:-} != --client ]]; then
    test "$EUID" -eq 0
    sysctl hw.ncpuonline
    test "$(sysctl -n hw.ncpuonline)" -eq "$NATIVE_BUILD_CORES"
    cd /
    "$0" --client root
    su -m bestie -c "$0 --client user"
    echo 'OpenBSD native package tests passed'
    exit
fi

mode=$2
if [[ $mode == root ]]; then
    test "$EUID" -eq 0
else
    test "$EUID" -ne 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
nonce="$mode-$(date +%s)-$$"
if [[ $mode == root ]]; then
    if build_recipe unexpectedRequisite --no-keep-failed > "$work/rejected" 2>&1; then
        echo 'stdenv accepted an unexpected transitive dependency' >&2
        exit 1
    fi
    if ! grep -Fq 'is not allowed to refer to' "$work/rejected" ||
        ! grep -Fq -- '-unexpected-bootstrap-input' "$work/rejected"; then
        cat "$work/rejected" >&2
        exit 1
    fi
fi
drv=$(nix-instantiate "$NATIVE_RECIPE" "${recipe_args[@]}" --argstr nonce "$nonce" -A client)
client=$(nix-store --realise "$drv" --add-root "$work/client" --indirect --keep-failed "${build_args[@]}")
libraries=$(readlink "$client/libraries")
for binary in dynamic static builtins tls cxx-dynamic cxx-static; do
    "$libraries/bin/$binary"
done
nix-store --verify-path "$libraries"
test "$(cat "$client/fetched")" = "native fetchurl $nonce"
"$client/testPython/bin/python3" -B <<'PY'
import ctypes
import os
import psutil
import zlib

callback = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int)(lambda value: value + 1)
assert callback(41) == 42
assert zlib.decompress(zlib.compress(b"native Python")) == b"native Python"
assert psutil.Process().pid == os.getpid()
swap = psutil.swap_memory()
assert 0 <= swap.used <= swap.total
print("native test Python checks passed")
PY

"$client/smoke/bin/hello"
"$client/smoke/bin/hello-cxx"
consumer=$(readlink "$client/consumer")
library=$(readlink "$client/library")
for output in "$client/smoke" "$library" "$consumer" "$libraries"; do
    uid=$(cat "$output/build-uid")
    test "$uid" -ne 0
    test "$(cat "$output/build-group")" = nixbld
done
nix-store --query --references "$consumer" | grep -Fx "$library"
nix-store --verify-path "$library" "$consumer"
"$consumer/bin/agentx-shared"
"$consumer/bin/agentx-archive"
echo "$mode daemon client: native libagentx and consumers passed"

pigz=$(readlink "$client/pigz")
zlib=$(readlink "$client/zlib")
test -s "$zlib/lib/libz.so"
test "$("$client/hello/bin/hello")" = 'Hello, world!'
printf 'native zlib and pigz\n' > "$work/plain"
"$pigz/bin/pigz" -c "$work/plain" > "$work/plain.gz"
"$pigz/bin/pigz" -dc "$work/plain.gz" > "$work/roundtrip"
cmp "$work/plain" "$work/roundtrip"
nix-store --query --references "$pigz" | grep -Fx "$zlib"
echo "$mode daemon client: Nixpkgs hello, zlib and pigz passed"
