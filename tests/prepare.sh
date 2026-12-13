# prepare.py supplies the source, expected output paths and guest settings.
set -euo pipefail
export NIX_REMOTE=daemon PYTHONDONTWRITEBYTECODE=1
work=$(mktemp -d /var/tmp/openbsd-test-build.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
curl --noproxy '*' -fsS "$url/source.nar" | nix-store --import

# Go's libc resolver tests require localhost forward and reverse lookups.
if (( need_hosts )) && [[ ! -e /etc/hosts ]]; then
    install -m 644 "$source/tests/go/hosts" /etc/hosts
fi
build=(nix --log-format raw build --accept-flake-config --impure
    --file "$source/tests/targets.nix" --argstr flakeRef "$source"
    --argstr expected "$expected" nativeInputs
    --max-jobs 1 --cores "$cores" --keep-failed -L)
if (( ! allow_toolchain )); then
    "${build[@]}" --dry-run > "$work/plan" 2>&1 || { cat "$work/plan" >&2; exit 1; }
    cat "$work/plan"
    if grep -Eq '/nix/store/[^ ]*-(llvm|clang|compiler-rt|libcxx|libcxxabi|libunwind)-[0-9][[:alnum:].+_-]*[.]drv' "$work/plan"; then
        echo 'Uncached toolchain inputs: run --suite native or --all, or use a prepared --vm-state.' >&2
        exit 1
    fi
fi
"${build[@]}" --print-out-paths -o "$work/result" > "$work/outputs"
if [[ -n $packages ]]; then
    # tmux opens /dev/ptm to create a terminal for each pane.
    su -l bestie -c "timeout 30 '$packages/packages/test-tmux'"
fi

bash "$source/tests/export.sh" "$url" "$work/outputs"
if [[ -n $base ]]; then
    "$base/sw/bin/nixos-rebuild" boot --store-path "$base"
fi
