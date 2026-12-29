# The console stays connected while DHCP is stopped.
readonly pgrep ifconfig route
readonly -A patterns
test "$(id -u)" -eq 0
test ! -e /run/current-system/bin/switch-to-configuration
test -d /nix/var/nix/daemon-socket
/etc/rc.d/nix_daemon check
# Exercise Boost.Context in the cross-built Nix under IBT.
nix --extra-experimental-features 'nix-command flakes' flake prefetch "path:$(mktemp -d)"
wait_for_dhcp vio0
/etc/rc.d/dhcpleased stop
expect_failure /etc/rc.d/dhcpleased check
expect_failure "$pgrep" -x dhcpleased
/etc/rc.d/dhcpleased start
wait_for_dhcp vio0
curl --noproxy '*' --fail --silent --show-error --retry 5 \
    --retry-delay 2 --retry-all-errors --connect-timeout 10 --max-time 30 \
    https://nix-openbsd.cachix.org/nix-cache-info | grep -Fx 'StoreDir: /nix/store'

check_network() {
    "$ifconfig" vio0 | grep 'mtu 1400'
    "$ifconfig" vio0 | grep 'inet6 2001:db8::2 '
    "$route" -n get -inet6 default | grep 'gateway: 2001:db8::1'
}
check_network
/etc/rc.d/network_interfaces start
check_network
"$ifconfig" pflog0 create 2>/dev/null || "$ifconfig" pflog0
"$ifconfig" pflog0 up

for name in "${!patterns[@]}"; do
    service=/etc/rc.d/$name
    pattern=${patterns[$name]}
    for ((attempt = 0; attempt < 2; attempt++)); do
        "$service" stop
        expect_failure "$service" check
        expect_failure "$pgrep" -xf "$pattern"
        # PF is disabled in this VM, so pflogd needs a forced start.
        "$service" -f start
        wait_for 10 "$service" check
        "$pgrep" -xf "$pattern"
    done
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
# Run the generated hook in its own shell, as rc.subr requires.
sed '/^rc_cmd /d' /etc/rc.d/network_interfaces > "$work/network_hook"
cat >> "$work/network_hook" <<'CHECK_NETWORK_FAILURE'
rc_exec() { return 29; }
status=0
rc_start || status=$?
test "$status" -eq 29
CHECK_NETWORK_FAILURE
chmod +x "$work/network_hook"
"$work/network_hook"
