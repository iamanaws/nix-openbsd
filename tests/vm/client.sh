# Run package and configuration builds as the regular VM user.
set -euo pipefail
mode=$1 url=$2 ref=$3 nonce=$4
test "$(id -u)" -ne 0
if [[ $mode == vm ]]; then
    work=$HOME/development-test
else
    work=$HOME/public-test
fi
mkdir -p "$work"
cd "$work"

if [[ $mode != workflow ]]; then
    nix build --accept-flake-config "$ref#hello" -o result
    test "$(result/bin/hello)" = 'Hello, world!'
    test "$(nix run --accept-flake-config "$ref#hello")" = 'Hello, world!'
    test "$(nix run --accept-flake-config "$ref#jq" -- -n '1 + 1')" = 2
fi
if [[ $mode == vm ]]; then
    test "$(nix run --offline --accept-flake-config "$ref#hello")" = 'Hello, world!'
    hello=$(readlink -f result)
    nix-store --verify-path "$hello"
    # A regular user cannot change the daemon's trusted signing keys.
    nix-store --realise "$hello" --option trusted-public-keys untrusted-test-key 2> rejected-key.log
    grep -q 'restricted setting' rejected-key.log

    nix run --accept-flake-config "$ref#sqlite-utils" -- --version
    nix run --accept-flake-config "$ref#python3" -- - <<'PY'
import contextlib, locale, os, select, sqlite3, sys, urllib.request

# Only a booted candidate kernel can exercise the pipe close fix.
reader, writer = os.pipe()
os.set_blocking(writer, False)
try:
    while True:
        os.write(writer, b"x" * 1024)
except BlockingIOError:
    pass
with contextlib.closing(select.kqueue()) as queue:
    queue.control([select.kevent(writer, filter=select.KQ_FILTER_WRITE, flags=select.KQ_EV_ADD)], 0)
    os.close(reader)
    events = queue.control(None, 1, 1)
    assert len(events) == 1 and events[0].flags & select.KQ_EV_EOF, events
os.close(writer)

assert locale.getencoding().lower() == "utf-8", locale.getencoding()
assert sys.stdout.encoding.lower() == "utf-8", sys.stdout.encoding
assert sqlite3.sqlite_version
request = urllib.request.Request(
    "https://nix-openbsd.cachix.org/nix-cache-info", headers={"User-Agent": "nix-openbsd-vm-test/1.0"}
)
with urllib.request.urlopen(request, timeout=30) as response:
    assert response.status == 200
PY
    nix shell --accept-flake-config "$ref#python3" "$ref#sqlite-utils" \
        -c python3 "${ref#path:}/tests/packages/sqlite-utils.py"
    echo USER_PACKAGE_PASS
    exit 0
fi

curl --noproxy '*' -fsS "$url/native-build.nix" -o native-build.nix
native=(--impure --file native-build.nix --argstr flakeRef "$ref" --argstr nonce "$nonce")
test "$(nix eval --raw "${native[@]}" system)" = x86_64-openbsd
nix build --accept-flake-config "${native[@]}" -L -o native-hello
test "$(native-hello/bin/hello)" = 'Hello, world!'
test "$(cat native-hello/build-uid)" -ne 0
test "$(cat native-hello/build-nonce)" = "$nonce"
nix-store --verify-path "$(readlink -f native-hello)"
echo NATIVE_BUILD_PASS

mkdir my-openbsd
cd my-openbsd
nix flake init --accept-flake-config -t "$ref#native-system"
curl --noproxy '*' -fsS "$url/test-user.nix" -o test-user.nix
sed -i 's|[.]/configuration[.]nix|./configuration.nix ./test-user.nix|' flake.nix
nix flake lock --override-input nix-openbsd "$ref"
drv=$(nix eval --raw .#nixosConfigurations.my-openbsd.config.system.build.toplevel.drvPath)
nix-store --realise --dry-run "$drv" > build-plan.log 2>&1
if grep -Eq '/nix/store/[^ ]*-(llvm|clang|compiler-rt|libcxx|libcxxabi|libunwind|gnum4|coreutils|perl)-[0-9.]+[.]drv$' build-plan.log; then
    cat build-plan.log
    echo 'Configuration build needs uncached build tools' >&2
    exit 1
fi
nixos-rebuild build --flake .#my-openbsd
readlink -f result > ../personal-system
echo PUBLIC_USER_WORKFLOW_PASS
