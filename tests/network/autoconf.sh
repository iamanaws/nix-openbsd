source "$(dirname "$0")/../network/lib.sh"

install() {
    /etc/rc.d/dhcpleased check
    /etc/rc.d/resolvd check
    ifconfig vio0 | grep "$flag"
    dhcpleasectl -l vio0 | grep 'inet 10[.]0[.]2[.]15 '
    check_base
    select_system "$role"
}

server() {
    test "$(readlink -f /run/current-system)" = "$(readlink -f "$fixtures/server")"
    /etc/rc.d/"$provider" check
    excludes "$flag" ifconfig vio1
    check_server
    python3 -B "$tests/generations/dns-check.py" --serve "$initial" "$changed" > /var/tmp/dns.log 2>&1 &
    wait_for 30 grep DNS_READY /var/tmp/dns.log
}

change() {
    local temporary
    temporary=$(mktemp "/etc/.$provider.conf.XXXXXXXX")
    cat "$fixtures/$replacement" > "$temporary"
    chmod 644 "$temporary"
    mv -f "$temporary" "/etc/$provider.conf"
    /etc/rc.d/"$provider" restart
    /etc/rc.d/"$provider" check
}

nameserver() {
    local servers
    servers=$(awk '$1 == "nameserver" { print $2 }' /etc/resolv.conf) || return 2
    if [[ ${2:-} == absent ]]; then
        expect_failure grep -Fx "$1" <<< "$servers"
    else
        grep -Fx "$1" <<< "$servers"
    fi
}

client() {
    /etc/rc.d/"$daemon" check
    /etc/rc.d/resolvd check
    ifconfig vio1 | grep "$flag"
    check_address "$@"
    wait_for 90 nameserver "${1:-$initial}"
    su -l bestie -c "python3 -c 'import socket; assert {a[4][0] for a in socket.getaddrinfo(\"$suite.a.dns.example.com\", 80, socket.AF_INET, socket.SOCK_STREAM)} == {\"192.0.2.10\"}'"
}

no_carrier() { ifconfig vio1 | grep 'status: no carrier'; }
disconnected() {
    wait_for 90 no_carrier
    /etc/rc.d/"$daemon" check
}

restart_service() {
    local rc=/etc/rc.d/$daemon
    expect_failure "$rc" reload
    "$rc" restart
    "$rc" check
    "$rc" stop
    expect_failure pgrep -x "$daemon"
    "$rc" start
}
