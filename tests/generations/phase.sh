# run.py supplies the resolved store paths and suite settings before this script.
set -euo pipefail
readonly base a b suite fixtures live_only required
phase=$1
url=$2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
    curl --noproxy '*' --retry 60 --retry-all-errors --retry-delay 1 --connect-timeout 5 \
        -fsS "$url/$1" -o "$work/$1"
}

# Boot and test can leave the running generation and the profile at different paths.
check_selection() {
    test /run/current-system -ef "$1"
    test /nix/var/nix/profiles/system -ef "$2"
    if (( $# == 3 )); then test "$(cat /boot/nixos/default.conf)" = "$3"; fi
}

service_pid() {
    ps -ax -o pid=,ppid=,comm= | awk -v name="$1" '
        $2 == 1 && $3 == name { pid=$1; count++ }
        END { if (count != 1) exit 1; print pid }
    '
}

install_systems() {
    /etc/rc.d/cron stop
    curl --noproxy '*' -fsS "$url/source.nar" | nix-store --import
    nix-store --check-validity "${required[@]}"
    "$a/sw/bin/nixos-rebuild" boot --store-path "$a"
    check_selection "$base" "$a"
    touch /root/generation-persistence
}

check_services() {
    local expected=$1
    case "$suite" in
        cron-fallback)
            if [[ $expected == live ]]; then
                fetch cron-check.sh
                source "$work/cron-check.sh"
            else
                /etc/rc.d/cron check
                test "$(cat /var/lib/cron-test/boots)" = $'boot\nboot'
                test "$(sqlite3 /var/lib/cron-test/jobs.db 'select count(distinct generation) from runs;')" = 2
            fi
            ;;
        generations)
            fetch assertions.sh
            # shellcheck source=../assertions.sh
            source "$work/assertions.sh"
            fetch ntpd-check.sh
            source "$work/ntpd-check.sh"
            case "$expected" in
                live)
                    fetch live-check.sh
                    source "$work/live-check.sh"
                    ;;
                b) ntpd_check 127.0.0.3; directory_check 750 root wheel ;;
                a) ntpd_check 127.0.0.2; directory_check 700 daemon daemon ;;
            esac
            ;;
        *)
            local args=("$expected")
            if [[ $suite == doas ]]; then args+=("${doas_tools:?}"); fi
            if [[ $expected == live ]]; then args+=("$fixtures"); fi
            fetch service_checks.py
            fetch "$suite-check.py"
            python3 -B "$work/$suite-check.py" "${args[@]}"
            ;;
    esac
}

directory_check() {
    local owner
    owner=$(id -u "$2"):$(awk -F: -v group="$3" '$1 == group { print $3 }' /etc/group)
    test "$(stat -c '%a:%u:%g' /var/lib/directory-test)" = "$1:$owner"
    test "$(cat /var/lib/directory-test/state)" = preserved
    test "$(stat -c '%a:%u:%g' /var/lib/directory-test/state)" = "600:$(id -u daemon):$(id -g daemon)"
}

case "$phase" in
    install) install_systems ;;
    a)
        check_services live
        if (( ! live_only )); then
            check_selection "$a" "$a"
            nixos-rebuild boot --store-path "$b"
            check_selection "$a" "$b"
        fi
        ;;
    b)
        check_selection "$b" "$b"
        nixos-rebuild boot --rollback
        check_selection "$b" "$a"
        check_services b
        ;;
    rollback)
        check_selection "$a" "$a"
        test -f /root/generation-persistence
        nix-store --query --roots "$a" | grep /nix/var/nix/profiles/
        nix-store --query --roots "$b" | grep /nix/var/nix/profiles/
        nix-store --gc
        nix-store --check-validity "$a" "$b"
        nixos-rebuild boot --store-path "$b"
        check_services a
        ;;
    recovery)
        check_selection "$a" "$b"
        test /run/booted-system -ef "$a"
        nixos-rebuild boot --rollback
        check_selection "$a" "$a"
        check_services a
        ;;
    *) echo "Unknown generation phase: $phase" >&2; exit 1 ;;
esac
/etc/rc.d/nix_daemon check
/etc/rc.d/sshd check
