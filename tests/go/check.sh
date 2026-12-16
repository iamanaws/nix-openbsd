set -euo pipefail
test "$(id -u)" -ne 0
inputs=$1
source=$2
work=$(mktemp -d /var/tmp/openbsd-go.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
export NIX_REMOTE=daemon GOTOOLCHAIN=local
export GOCACHE="$work/cache" GOPATH="$work/workspace"
"$inputs/toolchain/bin/go" version
CGO_ENABLED=0 "$inputs/toolchain/bin/go" build -o "$work/pure" "$source/tests/go/pure/main.go"
"$work/pure" | grep -Fx 'Go openbsd/amd64: HÉLLO'
nix build --accept-flake-config --impure --no-link --file "$source/tests/go" \
    --argstr flakeRef "$source" --argstr nonce regular-user pure cgo --max-jobs 1 --cores 2 -L
printf 'echo   hello\n' | "$inputs/shfmt/bin/shfmt" -ln posix | grep -Fx 'echo hello'
