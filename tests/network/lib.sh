# Sourced by the network suites under bash -eEuo pipefail.
source "$(dirname "$0")/../assertions.sh"
fixtures=$1
role=$2
shift 2
tests=$(dirname "$0")/..
trap 'echo "Network check failed at $BASH_SOURCE:$LINENO: $BASH_COMMAND" >&2' ERR

select_system() { nixos-rebuild boot --store-path "$fixtures/$1"; }

invalid_restart() {
    local service=$1 config=/etc/$1.conf before after
    before=$(pgrep -x "$service" | sort)
    test -n "$before"
    mv "$config" "$config.original"
    trap 'mv -f "$config.original" "$config"' EXIT
    printf 'invalid %s configuration\n' "$service" > "$config"
    chmod 600 "$config"
    expect_failure /etc/rc.d/"$service" restart
    after=$(pgrep -x "$service" | sort)
    test "$after" = "$before"
    mv -f "$config.original" "$config"
    trap - EXIT
    /etc/rc.d/"$service" check
}
