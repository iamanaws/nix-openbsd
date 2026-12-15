# run.py supplies the resolved store paths and suite settings before this script.
set -euo pipefail
phase=$1
url=$2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
    curl --noproxy '*' --retry 60 --retry-all-errors --retry-delay 1 --connect-timeout 5 \
        -fsS "$url/$1" -o "$work/$1"
}

install_systems() {
    # A clone of the preparation VM normally contains every requested input.
    if ! nix-store --check-validity "${required[@]}" 2>/dev/null; then
        curl --noproxy '*' -fsS "$url/source.nar" | nix-store --import
        nix-store --check-validity "${required[@]}"
    fi
    # Reused disks may contain data from an earlier generation test.
    /etc/rc.d/cron stop
    rm -rf /var/lib/cron-test /var/lib/directory-test
    case "$suite" in
        logging) rm -f /var/log/logging-* /root/logging-persistence ;;
        mail) rm -f /var/mail/bestie /var/mail/mail-test /root/mail-persistence /root/mail-queued ;;
        maintenance)
            rm -rf /var/lib/maintenance-test
            rm -f /root/maintenance-persistence /var/log/{daily,weekly,monthly,security}.out*
            ;;
    esac
    "$a/sw/bin/nixos-rebuild" boot --store-path "$a"
    test "$(readlink -f /run/current-system)" = "$base"
    touch /root/generation-persistence
    if [[ -n $personal ]]; then
        # Keep the template and its inputs through the rollback GC.
        fetch roots
        echo "$personal" >> "$work/roots"
        nix-store --add-root /root/native-input --realise --stdin < "$work/roots"
    fi
}

check_services() {
    local expected=$1
    case "$suite" in
        '') return 0 ;;
        live)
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
            local args=("$expected" "$a" "$b")
            if [[ $suite == doas ]]; then args+=("$doas_tools"); fi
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
            test "$(readlink -f /run/current-system)" = "$a"
            nixos-rebuild boot --store-path "$b"
            test "$(readlink -f /run/current-system)" = "$a"
        fi
        ;;
    b)
        test "$(readlink -f /run/current-system)" = "$b"
        nixos-rebuild boot --rollback
        test "$(readlink -f /nix/var/nix/profiles/system)" = "$a"
        check_services b
        ;;
    rollback)
        test "$(readlink -f /run/current-system)" = "$a"
        test -f /root/generation-persistence
        nix-store --query --roots "$a" | grep /nix/var/nix/profiles/
        nix-store --query --roots "$b" | grep /nix/var/nix/profiles/
        nix-store --gc
        nix-store --check-validity "$a" "$b"
        nixos-rebuild boot --store-path "$b"
        check_services a
        ;;
    recovery)
        test "$(readlink -f /run/current-system)" = "$a"
        test "$(readlink -f /run/booted-system)" = "$a"
        test "$(readlink -f /nix/var/nix/profiles/system)" = "$b"
        nixos-rebuild boot --rollback
        test "$(readlink -f /nix/var/nix/profiles/system)" = "$a"
        check_services a
        if [[ -n $personal ]]; then
            mkdir -p /root/my-openbsd
            cp "$project"/templates/native-system/*.nix /root/my-openbsd/
            chmod u+w /root/my-openbsd/*.nix
            cd /root/my-openbsd
            cp "$project/tests/vm/test-user.nix" .
            sed -i 's|[.]/configuration[.]nix|./configuration.nix ./test-user.nix|' flake.nix
            (umask 077 && awk -F: '$1 == "root" { print $2 }' /etc/master.passwd > /var/db/root.hash)
            nix flake lock --override-input nix-openbsd path:"$project"
            nixos-rebuild boot --flake .#my-openbsd
            test "$(readlink -f /nix/var/nix/profiles/system)" = "$personal"
        fi
        ;;
    personal)
        test "$(readlink -f /run/current-system)" = "$personal"
        test "$(hostname)" = my-openbsd
        ping=$(whereis ping)
        test -x "$ping"
        test "$ping" = "$(command -v ping)"
        bin="$work/bin"
        mkdir "$bin"
        ln -s "$ping" "$bin/ping"
        test "$(PATH="$bin:$PATH" whereis ping)" = "$bin/ping"
        test "$(ulimit -Sc)" = 0
        test "$(su -l bestie -c 'ulimit -Sc')" = 0
        test "$SHELL" = /run/current-system/sw/bin/ksh
        for user in nobody daemon sshd nixbld1; do
            shell=$(awk -F: -v user="$user" '$1 == user { print $7 }' /etc/passwd)
            test "${shell##*/}" = nologin
            test -x "$shell"
            if "$shell"; then exit 1; fi
        done
        case "$(nixos-version)" in *'@codeName@'*) exit 1 ;; esac
        test "$(nix shell --offline nixpkgs#hello -c hello)" = 'Hello, world!'
        test "$(nix-shell -p hello --run hello)" = 'Hello, world!'
        test "$(hello)" = 'Hello, world!'
        /etc/rc.d/resolvd check
        test ! -e /etc/rc.d/httpd
        test ! -e /etc/rc.d/relayd
        mkdir -p /home/bestie/system-test
        cp /root/my-openbsd/*.nix /root/my-openbsd/flake.lock /home/bestie/system-test/
        chown -R bestie /home/bestie/system-test
        su -l bestie -c 'cd system-test && nixos-rebuild build --flake .#my-openbsd'
        test "$(readlink -f /home/bestie/system-test/result)" = "$personal"
        cd /root/my-openbsd
        nixos-rebuild build --flake .#my-openbsd
        nixos-rebuild dry-activate --flake .#my-openbsd
        nixos-rebuild switch --flake .#my-openbsd
        echo PERSONAL_SYSTEM_PASS
        ;;
    *) echo "Unknown generation phase: $phase" >&2; exit 1 ;;
esac
/etc/rc.d/nix_daemon check
/etc/rc.d/sshd check
