source "$(dirname "$0")/lib.sh"
read -r number lan peer remote < "$fixtures/$role.lan"
ipv4=$lan.2
ipv6=2001:db8:$number::2
peer4=$remote.2
peer6=2001:db8:$peer::2

diagnostics() {
    bgpctl show
    bgpctl show rib
    netstat -rn
    ipsecctl -s all
    ikectl show sa
    tail -40 /var/log/messages
}

install() { select_system "$role"; }
traffic() { route -T 1 exec python3 -B "$tests/network/traffic.py" "$@"; }
ready() { ifconfig pair1 | grep -F "inet6 $ipv6 " | grep -v tentative; }
key() { sha256sum -c /var/tmp/network-key.sha256; }

endpoint() {
    test "$(hostname)" = "network-$number.test"
    test "$(sysctl -n net.inet.ip.forwarding)" = 1
    test "$(sysctl -n net.inet6.ip6.forwarding)" = 1
    test "$(id -u _bgpd)" = 75
    test "$(id -u _iked)" = 101
    test "$(stat -c '%a' /etc/iked.conf)" = 600
    test "$(stat -c '%a' /etc/iked/private)" = 700
    test "$(stat -c '%a' /etc/iked/private/local.key)" = 600
    /etc/rc.d/bgpd check
    /etc/rc.d/iked check
    pfctl -si | grep 'Status: Enabled'
    ifconfig pair1 | grep 'rdomain 1'
    ifconfig pair0 | grep 'patch: pair1'
    ifconfig pair1 | grep -F "inet $ipv4 "
    wait_for 60 ready
    route -n get default | grep -F 'gateway: 10.0.2.2'
    if [[ $role == left ]]; then route -n get default | grep -E 'priority: *42'; fi
    route -T 1 -n get default | grep -F "gateway: $lan.1"
    route -T 1 -n get -inet6 default | grep -F "gateway: 2001:db8:$number::1"
    if [[ -f /var/tmp/network-key.sha256 ]]; then
        key
    else
        sha256sum /etc/iked/private/local.key > /var/tmp/network-key.sha256
    fi
    traffic serve "$ipv4" "$ipv6" > /var/tmp/network-endpoint.log 2>&1 &
    local pid=$!
    wait_for 60 grep ENDPOINT_READY /var/tmp/network-endpoint.log
    kill -0 "$pid"
    for address in "$ipv4" "$ipv6"; do
        traffic probe "$address" 9000
        traffic probe "$address" 9001
    done
}

prefix() { bgpctl show rib | grep -F "$1"; }
gateway4() { route -n get "$peer4" | grep -F "gateway: 192.0.2.$peer"; }
gateway6() { route -n get -inet6 "$peer6" | grep -F "gateway: 2001:db8::$peer"; }
routes() {
    wait_for 60 prefix "$remote.0/24"
    wait_for 60 prefix "2001:db8:$peer::/64"
    wait_for 60 gateway4
    wait_for 60 gateway6
    route -n get "$peer4" | grep -E 'priority: *48'
    route -n get -inet6 "$peer6" | grep -E 'priority: *48'
    route -n show -inet6 | grep -F "2001:db8:$peer::/64"
}

withdrawn() {
    wait_for 60 excludes "$remote.0/24" bgpctl show rib
    wait_for 60 excludes "2001:db8:$peer::/64" bgpctl show rib
    excludes "gateway: 192.0.2.$peer" route -n get "$peer4"
    excludes "2001:db8:$peer::/64" route -n show -inet6
    blocked
}

ping_peer() {
    route -T 1 exec "$1" -n -c 1 -w 2 -I "$2" "$3"
}

transit() {
    wait_for "${1:-60}" ping_peer ping "$ipv4" "$peer4"
    traffic probe "$peer4" 9000
    wait_for "${1:-60}" ping_peer ping6 "$ipv6" "$peer6"
    traffic probe "$peer6" 9000
}

no_reply() {
    expect_failure ping_peer "$@" | grep -F '1 packets transmitted, 0 packets received'
}

blocked() {
    if [[ ${1:-} != inet6 ]]; then no_reply ping "$ipv4" "$peer4"; fi
    if [[ ${1:-} != inet ]]; then no_reply ping6 "$ipv6" "$peer6"; fi
}

forwarding() {
    case $1 in
        inet) sysctl net.inet.ip.forwarding="$2" ;;
        inet6) sysctl net.inet6.ip6.forwarding="$2" ;;
    esac
    if [[ $2 == 0 ]]; then pfctl -F states; fi
}

policy() {
    ln -sfn "$fixtures/$1-pf" /etc/pf.conf
    /etc/rc.d/pf start
    pfctl -F states
}

blocked_packets() {
    pfctl -s labels | awk '$1 == "blocked_udp" { packets += $3 } END { print packets+0 }'
}

traffic_policy() {
    local address before
    transit "${1:-60}"
    for address in "$peer4" "$peer6"; do
        before=$(blocked_packets)
        traffic probe "$address" 9001 --blocked
        test "$(blocked_packets)" -gt "$before"
    done
}

routed() {
    /etc/rc.d/iked stop
    ipsecctl -F
    policy routed
    routes
}

connected() { routes; transit; }
repeat_startup() { /etc/rc.d/network_interfaces start; connected; }

invalid_policy() {
    invalid_restart bgpd
    local before
    before=$(pfctl -sr | sha256sum)
    mv /etc/pf.conf /etc/pf.conf.original
    trap 'mv -f /etc/pf.conf.original /etc/pf.conf' EXIT
    echo 'invalid PF rules for regression test' > /etc/pf.conf
    expect_failure /etc/rc.d/pf start
    test "$before" = "$(pfctl -sr | sha256sum)"
    mv -f /etc/pf.conf.original /etc/pf.conf
    trap - EXIT
    transit
}

stop_bgp() { /etc/rc.d/bgpd stop; expect_failure pgrep -x bgpd; }
start_bgp() { /etc/rc.d/bgpd start; }

protected() {
    traffic_policy
    ipsecctl -s sa | grep 'esp tunnel'
    ipsecctl -s flow | grep -F '198.51.100.0/24'
    ipsecctl -s flow | grep -F '2001:db8:1::/64'
    key
}

capture() {
    tcpdump -n -i vio1 -w /var/tmp/network-wan.pcap 'ip or ip6' >/var/tmp/network-tcpdump.log 2>&1 &
    echo $! > /var/tmp/network-tcpdump.pid
    wait_for 60 grep 'listening on vio1' /var/tmp/network-tcpdump.log
}

verify_capture() {
    local pid
    pid=$(cat /var/tmp/network-tcpdump.pid)
    kill -INT "$pid"
    wait_for 60 expect_failure kill -0 "$pid"
    tcpdump -nr /var/tmp/network-wan.pcap esp > /var/tmp/network-esp.txt
    test -s /var/tmp/network-esp.txt
    tcpdump -nr /var/tmp/network-wan.pcap \
        "net $lan.0/24 or net $remote.0/24 or net 2001:db8:$number::/64 or net 2001:db8:$peer::/64" \
        > /var/tmp/network-cleartext.txt
    test ! -s /var/tmp/network-cleartext.txt
}

start_ike() { /etc/rc.d/iked start; }
restart_ike() { invalid_restart iked; transit; /etc/rc.d/iked restart; key; }
stop_ike() { /etc/rc.d/iked stop; ipsecctl -F; pfctl -F states; }
fail_closed() { routes; blocked; }
recovered() { routes; traffic_policy 180; key; }

"$@"
