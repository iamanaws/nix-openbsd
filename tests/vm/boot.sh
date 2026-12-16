# Each phase runs as root after a separate boot of the same test disk.
set -euo pipefail

fresh() {
    local mode=$1 url=$2 ref=$3 expected=$4 sqlite=$5 nonce=$6 personal=$7
    # Exercise the coroutine used for flake downloads.
    (ulimit -c 0; nix flake prefetch "path:$(mktemp -d)")
    test "$(readlink -f /run/current-system)" = "$expected"
    local dhcp=dhcpleased
    if [[ $mode == public ]]; then
        test -e /etc/rc.d/dhcpleased || dhcp=dhcpcd
    elif [[ $mode == vm ]]; then
        local missing
        missing=$(nix-store --check-validity --print-invalid "$sqlite")
        test "$missing" = "$sqlite"
        mount | grep ' /boot/efi '
        mount | grep 'on /run type tmpfs'
        cmp /etc/ssl/cert.pem /etc/ssl/certs/ca-bundle.crt
        test "$(TZ=America/New_York date --date='2024-01-01 00:00 UTC' +%z)" = -0500
        test "$(TZ=America/New_York date --date='2024-07-01 00:00 UTC' +%z)" = -0400
        disklabel sd0
        awk -F: '$1 == "daemon" { if ($2 != "*") exit 1; found=1 } END { if (!found) exit 1 }' /etc/master.passwd
        test "$(wc -c < /etc/random.seed)" -ge 512
        curl -fsS https://nix-openbsd.cachix.org/nix-cache-info
    fi
    if [[ $mode != public ]]; then
        curl --noproxy '*' -fsS "$url/source.nar" | nix-store --import
    fi
    for service in nix_daemon sshd "$dhcp" httpd relayd cron syslogd; do
        /etc/rc.d/"$service" check
    done
    local command
    printf -v command 'curl --noproxy "*" -fsS %q -o client.sh && bash client.sh %q %q %q %q' \
        "$url/client.sh" "$mode" "$url" "$ref" "$nonce"
    su -l bestie -c "$command"
    if [[ $mode == vm ]]; then
        sha256sum /etc/ssh/ssh_host_*_key.pub > /root/ssh-host-keys.sha256
    else
        (umask 077 && awk -F: '$1 == "root" { print $2 }' /etc/master.passwd > /var/db/root.hash)
        if [[ $mode == workflow ]]; then
            test "$(cat /home/bestie/public-test/personal-system)" = "$personal"
            curl --noproxy '*' -fsS "$url/roots" | nix-store --realise --add-root /root/native-input --stdin
            nixos-rebuild boot --flake /home/bestie/public-test/my-openbsd#my-openbsd
            test "$(readlink -f /nix/var/nix/profiles/system)" = "$personal"
        else
            nixos-rebuild boot --store-path "$(cat /home/bestie/public-test/personal-system)"
        fi
    fi
}

check_template() {
    local personal=$1 flake=/home/bestie/public-test/my-openbsd ping bin user shell version
    # nix-shell needs the toolchain from the native build.
    test "$(nix-shell -p hello --run hello)" = 'Hello, world!'
    nix-store --gc
    test "$(nix eval --offline --raw "$flake#nixosConfigurations.my-openbsd.config.system.build.toplevel.outPath")" = "$personal"
    nixos-rebuild build --flake "$flake#my-openbsd"
    test "$(readlink -f result)" = "$personal"
    ping=$(whereis ping)
    test -x "$ping"
    test "$ping" = "$(command -v ping)"
    bin=$(mktemp -d)
    ln -s "$ping" "$bin/ping"
    test "$(PATH="$bin:$PATH" whereis ping)" = "$bin/ping"
    rm -rf "$bin"
    test "$(ulimit -Sc)" = 0
    test "$(su -l bestie -c 'ulimit -Sc')" = 0
    test "$SHELL" = /run/current-system/sw/bin/ksh
    for user in nobody daemon sshd nixbld1; do
        shell=$(awk -F: -v user="$user" '$1 == user { print $7 }' /etc/passwd)
        test "${shell##*/}" = nologin
        test -x "$shell"
        local status=0
        "$shell" || status=$?
        test "$status" -eq 1
    done
    version=$(nixos-version)
    case "$version" in *'@codeName@'*) exit 1 ;; esac
    test "$(nix shell --offline nixpkgs#hello -c hello)" = 'Hello, world!'
}

# Expand the login shell's variables as bestie.
# shellcheck disable=SC2016
case $1 in
    fresh)
        shift
        fresh "$@"
        ;;
    restart)
        sha256sum -c /root/ssh-host-keys.sha256
        /etc/rc.d/nix_daemon check
        su -l bestie -c 'test -x development-test/result/bin/hello && development-test/result/bin/hello'
        exit 0
        ;;
    personal)
        personal=$(cat /home/bestie/public-test/personal-system)
        test "$(readlink -f /run/current-system)" = "$personal"
        test "$(hostname)" = my-openbsd
        if [[ $2 == workflow ]]; then
            check_template "$personal"
        fi
        su -l bestie -c 'test -f "$(man -w nixos-rebuild)" && apropos nixos-rebuild | grep -F "nixos-rebuild(8)"'
        test "$(hello)" = 'Hello, world!'
        /etc/rc.d/resolvd check
        test ! -e /etc/rc.d/httpd
        test ! -e /etc/rc.d/relayd
        cd /home/bestie/public-test/my-openbsd
        sed -i '/networking.hostName/a\  environment.variables.PUBLIC_SWITCH_TEST = "passed";' configuration.nix
        su -l bestie -c 'cd public-test/my-openbsd && nixos-rebuild build --flake .#my-openbsd'
        nixos-rebuild dry-activate --flake .#my-openbsd
        nixos-rebuild test --flake .#my-openbsd
        test "$(readlink -f /nix/var/nix/profiles/system)" = "$personal"
        su -l bestie -c 'test "$PUBLIC_SWITCH_TEST" = passed'
        nixos-rebuild switch --flake .#my-openbsd
        readlink -f /run/current-system > /root/switched-system
        nixos-rebuild list-generations
        ;;
    switched)
        test "$(readlink -f /run/current-system)" = "$(cat /root/switched-system)"
        su -l bestie -c 'test "$PUBLIC_SWITCH_TEST" = passed'
        nixos-rebuild switch --rollback
        test "$(readlink -f /run/current-system)" = "$(cat /home/bestie/public-test/personal-system)"
        su -l bestie -c 'test -z "${PUBLIC_SWITCH_TEST:-}"'
        ;;
    rollback)
        test "$(readlink -f /run/current-system)" = "$(cat /home/bestie/public-test/personal-system)"
        test "$(readlink -f /nix/var/nix/profiles/system)" = "$(readlink -f /run/current-system)"
        su -l bestie -c 'test -z "${PUBLIC_SWITCH_TEST:-}" && test "$(hello)" = "Hello, world!"'
        echo PUBLIC_WORKFLOW_PASS
        ;;
    *) exit 2 ;;
esac
/etc/rc.d/nix_daemon check
/etc/rc.d/sshd check
