# rc.d checks, grep and pgrep return 1 for a negative result.
expect_failure() {
    local status=0
    "$@" || status=$?
    if (( status != 1 )); then
        echo "Expected exit 1 from $*, got $status" >&2
        return 1
    fi
}

# A failed query must never count as evidence that a value disappeared.
excludes() {
    local needle=$1 output
    shift
    output=$("$@") || return 2
    [[ $output != *"$needle"* ]]
}

wait_for() {
    local seconds=$1 i
    shift
    for ((i = 0; i < seconds; i++)); do
        if "$@"; then return 0; fi
        sleep 1
    done
    echo "Timed out waiting for $*" >&2
    if declare -F diagnostics >/dev/null; then diagnostics; fi
    "$@"
}

# The daemon can be running before its control socket accepts connections.
wait_for_dhcp() {
    /etc/rc.d/dhcpleased check
    wait_for 10 dhcpleasectl -l "$1"
    dhcpleasectl -w 30 "$1"
}
