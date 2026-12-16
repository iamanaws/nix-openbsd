set -euo pipefail
# shellcheck source=../assertions.sh
source "$(dirname "$0")/assertions.sh"
fixtures=$1
previous=$2
rebuild="$previous/sw/bin/nixos-rebuild"
pfctl="$previous/sw/bin/pfctl"
check_pf_removed() {
    local remaining interfaces
    test ! -e /etc/pf.conf
    test ! -e /etc/pf.os
    "$pfctl" -si | grep -F 'Status: Disabled'
    remaining=$("$pfctl" -sr)
    test -z "$remaining"
    interfaces=$("$pfctl" -sI -v)
    expect_failure grep -F '(skip)' <<< "$interfaces"
}
rules=$("$pfctl" -sr)
test -n "$rules"
"$rebuild" test --store-path "$fixtures/no-pf"
check_pf_removed
expect_failure "$rebuild" test --store-path "$fixtures/failed-pf-start" >/tmp/pf-start.log 2>&1
grep -F 'restoring the previous configuration' /tmp/pf-start.log
expect_failure grep -F 'Recovery incomplete' /tmp/pf-start.log
test "$(readlink -f /run/current-system)" = "$(readlink -f "$fixtures/no-pf")"
check_pf_removed
"$rebuild" test --store-path "$previous"
"$pfctl" -si | grep -F 'Status: Enabled'
restored=$("$pfctl" -sr)
test "$restored" = "$rules"
# The extra daemons use an isolated Ethernet interface inside the guest.
ifconfig vether0 create
ifconfig pflog0 create 2>/dev/null || ifconfig pflog0 >/dev/null
routing=$fixtures/routing
"$rebuild" test --store-path "$routing"
grep -F '/dev/sd9a /mnt/manual ffs rw,noauto' /etc/fstab
for service in bgpd dhcpd iked ospfd pflogd rad ripd dhcpleased snmpd relayd; do
    /etc/rc.d/$service check
done
pfctl -sr | grep live-routing
ipsecctl -s flow | grep -F '198.18.42.3'
printf '%s\n' 'flow esp out from 198.18.42.1 to 198.18.42.99 type deny' | ipsecctl -f -
"$rebuild" test --store-path "$fixtures/flows"
flows=$(ipsecctl -s flow)
grep -F '198.18.42.2' <<< "$flows"
grep -F '198.18.42.4' <<< "$flows"
expect_failure grep -F '198.18.42.3' <<< "$flows"
"$rebuild" test --store-path "$fixtures/ikev1"
/etc/rc.d/isakmpd check
test -s /etc/ssh/generation_host_key
/etc/rc.d/sshd check
flows=$("$routing/sw/bin/ipsecctl" -s flow)
grep -F '198.18.42.99' <<< "$flows"
expect_failure grep -E '198\.18\.42\.[24]([^0-9]|$)' <<< "$flows"
excludes live-routing "$pfctl" -sr
excludes 'inet 198.18.42.1 ' ifconfig vether0
for service in bgpd dhcpd iked ospfd pflogd rad ripd; do
    expect_failure "$routing/etc/rc.d/$service" check
done
"$rebuild" test --store-path "$previous"
expect_failure grep -F '/mnt/manual' /etc/fstab
expect_failure "$fixtures/ikev1/etc/rc.d/isakmpd" check
ifconfig vether0 destroy
"$rebuild" test --store-path "$fixtures/dhcpcd"
/etc/rc.d/dhcpcd check
expect_failure "$previous/etc/rc.d/dhcpleased" check
"$rebuild" test --store-path "$previous"
/etc/rc.d/dhcpleased check
/etc/rc.d/slaacd check
expect_failure "$fixtures/dhcpcd/etc/rc.d/dhcpcd" check
