set -euo pipefail

if [[ -n ${NATIVE_NIX_BIN:-} ]]; then
    export PATH="$NATIVE_NIX_BIN:$PATH"
    test "$(command -v nix)" = "$NATIVE_NIX_BIN/nix"
fi

build_args=(--max-jobs 1 --cores "$NATIVE_BUILD_CORES" --option substitute true --option fallback true)

if [[ ${1:-} == --all ]]; then
    export NIX_REMOTE=daemon
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    "$0" --toolchain
    "$0" --cxx
    "$0" --nix
    recipe_args=(
        --argstr nixbsdSource "$NATIVE_NIXBSD"
        --argstr nixPackageSource "$(dirname "$NATIVE_PACKAGES")/native-nix.nix"
        --argstr environment "$NATIVE_ENVIRONMENT"
        --argstr packageSetSource "$NATIVE_PACKAGES"
        --argstr consumerSource "$NATIVE_CONSUMER"
    )
    # Keep every compiler output, including development headers, for reuse on the host.
    for target in toolchainOutputs toolchainChecks cxxChecks nativeNix; do
        nix-build "$NATIVE_RECIPE" "${recipe_args[@]}" --argstr nonce "$target" \
            -A "$target" --no-out-link "${build_args[@]}" >> "$work/roots"
    done
    native_nix=$(nix-build "$NATIVE_RECIPE" "${recipe_args[@]}" --argstr nonce nativeNix \
        -A nativeNix --no-out-link "${build_args[@]}")
    "$native_nix/bin/nix" --extra-experimental-features 'nix-command flakes' \
        build --accept-flake-config --impure --no-link --print-out-paths \
        --max-jobs 1 --cores "$NATIVE_BUILD_CORES" --keep-failed -L \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.packages" \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.libevent" \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.cffi-callbacks" \
        "$NATIVE_PROJECT#checks.x86_64-openbsd.sqlite-utils" \
        "$NATIVE_PROJECT#native-system" >> "$work/roots"
    consumer=$("$native_nix/bin/nix" --extra-experimental-features 'nix-command flakes' \
        eval --raw "$NATIVE_PROJECT#checks.x86_64-openbsd.packages.outPath")
    su -l bestie -c "timeout 30 $consumer/test-tmux"
    sort -u "$work/roots" -o "$work/roots"
    cat "$work/roots"
    if [[ -n ${NATIVE_EXPORT_URL:-} ]]; then
        curl --noproxy '*' --fail --silent --show-error "$NATIVE_KNOWN_URL" > "$work/known"
        nix-store --query --requisites $(cat "$work/roots") \
            | sort -u | grep -Fxv -f "$work/known" > "$work/paths"
        nix-store --export $(cat "$work/paths") > "$work/outputs.nar"
        curl --noproxy '*' --fail --silent --show-error \
            --upload-file "$work/outputs.nar" "$NATIVE_EXPORT_URL"
    fi
    echo 'OpenBSD native validation passed'
    exit
fi

if [[ ${1:-} == --nix-checks ]]; then
    exec bash "$(dirname "$NATIVE_RECIPE")/nix-checks.sh" "$2" "$0"
fi

if [[ ${1:-} == --prepare-only ]]; then
    exec nix-instantiate "$NATIVE_RECIPE" -A pkgs.hello.drvPath \
        --argstr environment "$NATIVE_ENVIRONMENT" \
        --argstr packageSetSource "$NATIVE_PACKAGES" \
        --argstr consumerSource "$NATIVE_CONSUMER" \
        --argstr nonce prepare --eval --strict
fi

if [[ ${1:-} == --cxx || ${1:-} == --toolchain || ${1:-} == --nix ]]; then
    target=cxxChecks
    if [[ $1 == --toolchain ]]; then target=toolchainChecks; fi
    if [[ $1 == --nix ]]; then
        target=nativeNix
        build_args+=(--show-trace)
    fi
    export NIX_REMOTE=daemon
    output=$(nix-build "$NATIVE_RECIPE" -A "$target" \
        --argstr nixbsdSource "$NATIVE_NIXBSD" \
        --argstr nixPackageSource "$(dirname "$NATIVE_PACKAGES")/native-nix.nix" \
        --argstr environment "$NATIVE_ENVIRONMENT" \
        --argstr packageSetSource "$NATIVE_PACKAGES" \
        --argstr consumerSource "$NATIVE_CONSUMER" \
        --argstr nonce "$target" \
        --no-out-link --keep-failed \
        "${build_args[@]}")
    echo "$output"
    if [[ $1 == --nix ]]; then
        exec bash "$(dirname "$NATIVE_RECIPE")/nix-checks.sh" "$output" "$0"
    fi
    exit
fi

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

export NIX_REMOTE=daemon
mode=$2
if [[ $mode == root ]]; then
    test "$EUID" -eq 0
else
    test "$EUID" -ne 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
nonce="$mode-$(date +%s)-$$"
args=(
    --argstr environment "$NATIVE_ENVIRONMENT"
    --argstr packageSetSource "$NATIVE_PACKAGES"
    --argstr consumerSource "$NATIVE_CONSUMER"
    --argstr nonce "$nonce"
)
# Reject a final stdenv that still retains a seed tool or runtime.
nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A seedClosure > "$work/seed-closure.drv"
nix-store --realise "$(cat "$work/seed-closure.drv")" "${build_args[@]}" > /dev/null
# Exercise the compiler and linker overrides used while bootstrapping libc.
nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A noLibc > "$work/no-libc.drv"
# Bootstrap source fetchers must evaluate without Linux-only dependencies.
nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A pkgs.netbsd.source.drvPath \
    --eval --strict > /dev/null
nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A libraries > "$work/libraries.drv"
libraries=$(nix-store --realise "$(cat "$work/libraries.drv")" --keep-failed "${build_args[@]}")
for binary in dynamic static builtins tls cxx-dynamic cxx-static; do
    "$libraries/bin/$binary"
done
nix-store --verify-path "$libraries"
nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A fetched > "$work/fetched.drv"
fetched=$(nix-store --realise "$(cat "$work/fetched.drv")" --keep-failed "${build_args[@]}")
test "$(cat "$fetched")" = "native fetchurl $nonce"
nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A testPython > "$work/python.drv"
test_python=$(nix-store --realise "$(cat "$work/python.drv")" --keep-failed "${build_args[@]}")
"$test_python/bin/python3" -B <<'PY'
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

nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A smoke > "$work/smoke.drv"
smoke=$(nix-store --realise "$(cat "$work/smoke.drv")" --keep-failed "${build_args[@]}")
"$smoke/bin/hello"
"$smoke/bin/hello-cxx"
nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A consumer > "$work/consumer.drv"
drv=$(cat "$work/consumer.drv")
consumer=$(nix-store --realise "$drv" --keep-failed "${build_args[@]}")
library=$(nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A library.outPath --eval --strict --json \
    | tr -d '"')
for output in "$smoke" "$library" "$consumer" "$libraries"; do
    uid=$(cat "$output/build-uid")
    test "$uid" -ne 0
    test "$(cat "$output/build-group")" = nixbld
done
nix-store --query --references "$consumer" | grep -Fx "$library"
nix-store --verify-path "$library" "$consumer"
"$consumer/bin/agentx-shared"
"$consumer/bin/agentx-archive"
echo "$mode daemon client: native libagentx and consumers passed"

for package in hello zlib pigz; do
    nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A "pkgs.$package" > "$work/$package.drv"
    nix-store --realise "$(cat "$work/$package.drv")" --keep-failed \
        "${build_args[@]}" > /dev/null
    nix-instantiate "$NATIVE_RECIPE" "${args[@]}" -A "pkgs.$package.outPath" \
        --eval --strict --json | tr -d '"' > "$work/$package.out"
done
hello=$(cat "$work/hello.out")
pigz=$(cat "$work/pigz.out")
zlib=$(cat "$work/zlib.out")
test "$("$hello/bin/hello")" = 'Hello, world!'
printf 'native zlib and pigz\n' > "$work/plain"
"$pigz/bin/pigz" -c "$work/plain" > "$work/plain.gz"
"$pigz/bin/pigz" -dc "$work/plain.gz" > "$work/roundtrip"
cmp "$work/plain" "$work/roundtrip"
nix-store --query --references "$pigz" | grep -Fx "$zlib"
echo "$mode daemon client: Nixpkgs hello, zlib and pigz passed"
