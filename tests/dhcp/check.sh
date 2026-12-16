source "$(dirname "$0")/../network/autoconf.sh"
suite=dhcp
flag=AUTOCONF4
provider=dhcpd
daemon=dhcpleased
initial=192.0.2.1
changed=192.0.2.254
replacement=renewal

check_base() {
    test ! -e /etc/rc.d/dhcpcd
    curl --retry 5 --retry-all-errors --retry-delay 1 -fsS https://nix-openbsd.cachix.org/nix-cache-info
}

check_server() { test ! -e /etc/rc.d/dhcpcd; }
leased() { dhcpleasectl -l vio1 | grep -F '192.0.2.100'; }
renewed() { dhcpleasectl -l vio1 | grep -E 'nameservers 192[.]0[.]2[.]254([[:space:]]|$)'; }

check_address() {
    test "$(readlink -f /run/current-system)" = "$(readlink -f "$fixtures/client")"
    test ! -e /etc/rc.d/dhcpcd
    test "$(id -u _dhcp)" = 77
    test "$(stat -c '%U:%G:%a' /var/db/dhcpleased)" = root:wheel:755
    wait_for 60 leased
    test -s /var/db/dhcpleased/vio1
}

renew() {
    # Automatic renewal updates the lease. DNS changes on reacquisition.
    wait_for 60 renewed
    client
}

recovered() {
    client "$changed"
    nameserver "$initial" absent
}

restart() {
    invalid_restart dhcpleased
    restart_service
    wait_for_dhcp vio1
    /etc/rc.d/network_interfaces start
    touch /var/db/dhcpleased/test-persistence
    client "$changed"
}

reboot() {
    test -f /var/db/dhcpleased/test-persistence
    client "$changed"
}

"$@"
