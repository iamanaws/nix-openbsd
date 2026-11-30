set -eu
fixtures=$1
previous=$2
rebuild="$previous/sw/bin/nixos-rebuild"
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
ipsecctl -s flow | grep -F '198.18.42.2'
ipsecctl -s flow | grep -F '198.18.42.4'
if ipsecctl -s flow | grep -F '198.18.42.3'; then exit 1; fi
"$rebuild" test --store-path "$fixtures/ikev1"
/etc/rc.d/isakmpd check
test -s /etc/ssh/generation_host_key
/etc/rc.d/sshd check
flows=$("$routing/sw/bin/ipsecctl" -s flow)
printf '%s\n' "$flows" | grep -F '198.18.42.99'
if printf '%s\n' "$flows" | grep -E '198\.18\.42\.[24]([^0-9]|$)'; then exit 1; fi
if pfctl -sr | grep live-routing; then exit 1; fi
if ifconfig vether0 | grep 'inet 198.18.42.1 '; then exit 1; fi
for service in bgpd dhcpd iked ospfd pflogd rad ripd; do
    if "$routing/etc/rc.d/$service" check; then exit 1; fi
done
"$rebuild" test --store-path "$previous"
if grep -F '/mnt/manual' /etc/fstab; then exit 1; fi
if "$fixtures/ikev1"/etc/rc.d/isakmpd check; then exit 1; fi
ifconfig vether0 destroy
"$rebuild" test --store-path "$fixtures/dhcpcd"
/etc/rc.d/dhcpcd check
if "$previous/etc/rc.d/dhcpleased" check; then exit 1; fi
"$rebuild" test --store-path "$previous"
/etc/rc.d/dhcpleased check
/etc/rc.d/slaacd check
if "$fixtures/dhcpcd/etc/rc.d/dhcpcd" check; then exit 1; fi
