source "$(dirname "$0")/../network/autoconf.sh"
suite=slaac
flag=AUTOCONF6
provider=rad
daemon=slaacd
initial=2001:db8:100::53
changed=2001:db8:100::54
replacement=changed

check_base() { /etc/rc.d/slaacd check; }
check_server() {
    test ! -e /etc/rc.d/slaacd
    /etc/rc.d/sysctl start
    /etc/rc.d/sysctl_lastload start
    test "$(sysctl -n net.inet6.ip6.forwarding)" = 1
}

address() { ifconfig "$1" | grep "inet6 2001:db8:$2:" | grep -v tentative | grep "${3:-.}"; }
advertised_route() { route -n get -inet6 default | grep 'interface: vio1'; }

check_address() {
    local prefix=${2:-100}
    /etc/rc.d/dhcpleased check
    test "$(id -u _slaacd)" = 115
    test "$(id -g _slaacd)" = 115
    test "$(stat -c '%a' /var/empty)" = 555
    wait_for 90 address vio1 "$prefix"
    wait_for 90 advertised_route
    route -n show -inet6 | grep -F default
    excludes AUTOCONF6 ifconfig vio0
    excludes AUTOCONF6 ifconfig vio2
    ifconfig vio2 | grep 'inet6 2001:db8:300::2 '
    test "$(ifconfig vio2 | grep -c 'inet6 2001:db8:300:')" = 1
    slaacctl show interface vio1
    if [[ ${3:-} == no-temporary ]]; then
        excludes temporary ifconfig vio1
    else
        wait_for 90 address vio1 "$prefix" temporary
    fi
}

# Suspend rad without sending a final withdrawal advertisement.
pause() { pkill -STOP -x rad; }
resume() { pkill -CONT -x rad; }
deprecated() { wait_for 90 address vio1 100 deprecated; }

withdrawn() {
    wait_for 90 nameserver "$initial" absent
    wait_for 90 excludes 'inet6 2001:db8:100:' ifconfig vio1
}

expired() {
    wait_for 90 excludes default route -n show -inet6
    withdrawn
    /etc/rc.d/slaacd check
}

solicit() { slaacctl send solicitation vio1; client; }
recovered() { client "$changed" 200; }
renew() {
    slaacctl send solicitation vio1
    recovered
    withdrawn
}

restart() {
    restart_service
    slaacctl send solicitation vio1
    /etc/rc.d/network_interfaces start
    recovered
    select_system no-temporary
}

reboot() {
    client "$changed" 200 no-temporary
    select_system explicit-static
}

explicit_static() {
    ifconfig vio2 | grep AUTOCONF6
    ifconfig vio2 | grep 'inet6 2001:db8:300::2 '
    wait_for 90 address vio2 300 autoconf
}

"$@"
