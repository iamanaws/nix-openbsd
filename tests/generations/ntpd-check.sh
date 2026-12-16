# Loopback peers need no public server or clock changes.
ntpd_changed() {
    local current
    current=$(service_pid ntpd)
    test "$current" != "$1"
}

ntpd_peer() { ntpctl -s peers | grep -F "$1"; }
ntpd_check() {
    /etc/rc.d/ntpd check
    service_pid ntpd >/dev/null
    wait_for 10 ntpd_peer "$1"
    ntpctl -s status
}

# Check all children as well as the service parent.
no_ntpd() { ps -ax -o comm= | expect_failure grep -E '^[[:space:]]*ntpd[[:space:]]*$'; }
ntpd_stopped() {
    expect_failure /etc/rc.d/ntpd check
    wait_for 10 no_ntpd
}
