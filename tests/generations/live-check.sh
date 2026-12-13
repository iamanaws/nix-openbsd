# Sourced by phase.sh after the first boot into generation A.
test "$(readlink -f /run/current-system)" = "$a"
set -E
trap 'status=$?; trap - ERR; tail -n 20 /var/cron/log >&2 || true; ls -ld /var/lib/cron-test >&2 || true; exit "$status"' ERR
rebuild="$a/sw/bin/nixos-rebuild"
fetch ssh-check.sh
source "$work/ssh-check.sh"
ssh_setup
ssh_process() { ps -ax -o pid=,comm= | awk '$2 == "sshd" { print $1 }'; }
ssh_pid=$(ssh_process)
test -n "$ssh_pid"
initial_hostname=$(hostname)
initial_forwarding=$(sysctl -n net.inet.ip.forwarding)
ntpd_check 127.0.0.2
ntpd_pid=$(ntpd_process)
cron_process() { ps -ax -o pid=,ppid=,comm= | awk '$2 == 1 && $3 == "cron" { print $1 }'; }
cron_pid=$(cron_process)
test -n "$cron_pid"
cron_boots=$(cat /var/lib/cron-test/boots)
test "$cron_boots" = boot
test ! -L /etc/crontab
test "$(stat -c %a /etc/crontab)" = 600
failures=(invalid invalid-sshd invalid-ntpd)
if (( with_cronctl )); then
    fetch cron-check.sh
    bash "$work/cron-check.sh"
    failures+=(invalid-cron)
    cron_timeout=90
else
    if command -v cronctl; then echo "Unexpected cronctl"; exit 1; fi
    cron_timeout=150
fi
cron_wait() {
    # Automatic reload happens after scheduling, so the first job can need another tick.
    deadline=$((SECONDS + cron_timeout))
    while ! sqlite3 -readonly /var/lib/cron-test/jobs.db "select generation from runs where generation = '$1';" 2>/dev/null | grep -q "$1"; do
        test "$SECONDS" -lt "$deadline" || { echo "Cron job $1 did not run"; return 1; }
        sleep 1
    done
    test "$(cron_process)" = "$cron_pid"
    test "$(cat /var/lib/cron-test/boots)" = "$cron_boots"
    test "$(sqlite3 /var/lib/cron-test/jobs.db 'select distinct uid from runs;')" = "$(id -u daemon)"
}
cron_wait a
for service in nix_daemon sshd dhcpleased httpd relayd cron syslogd ntpd sensorsd snmpd resolvd; do
    /etc/rc.d/$service check
done
directory=/var/lib/directory-test
printf 'preserved\n' > "$directory/state"
chown daemon:daemon "$directory/state"
chmod 0600 "$directory/state"
printf 'blocker\n' > "$directory/blocker"
directory_check 700 daemon daemon
# Reapply the current generation to repair drift without touching its contents.
chmod 0777 "$directory"
chown root:wheel "$directory"
"$a/bin/switch-to-configuration" test
test "$(ntpd_process)" = "$ntpd_pid"
directory_check 700 daemon daemon
default=$(cat /boot/nixos/default.conf)
"$b/bin/switch-to-configuration" dry-activate
test "$(readlink -f /run/current-system)" = "$a"
directory_check 700 daemon daemon
test ! -e "$directory/new"
test "$(ntpd_process)" = "$ntpd_pid"
for failure in "${failures[@]}" failed-start failed-ntpd-start failed-activation failed-directories; do
    ntpd_pid=$(ntpd_process)
    if "$rebuild" switch --store-path "$fixtures/$failure"; then echo "Unexpected success: $failure"; exit 1; fi
    test "$(readlink -f /run/current-system)" = "$a"
    test "$(readlink -f /nix/var/nix/profiles/system)" = "$(readlink -f "$fixtures/$failure")"
    test "$(cat /boot/nixos/default.conf)" = "$default"
    directory_check 700 daemon daemon
    test "$(cat "$directory/blocker")" = blocker
    /etc/rc.d/httpd check
    curl -fsS http://127.0.0.1:8080/ | grep NixBSD
    ntpd_check 127.0.0.2
    case "$failure" in
        invalid*) test "$(ntpd_process)" = "$ntpd_pid" ;;
        failed-ntpd-start) test "$(ntpd_process)" != "$ntpd_pid" ;;
    esac
done
"$rebuild" boot --store-path "$a"
if (( with_cronctl )); then
    touch /run/cron-fail-reload
    if "$b/bin/switch-to-configuration" test; then echo 'Unexpected reload success'; exit 1; fi
    test "$(readlink -f /run/current-system)" = "$a"
    test "$(readlink -f /nix/var/nix/profiles/system)" = "$a"
    test "$(cat /boot/nixos/default.conf)" = "$default"
    test "$(cron_process)" = "$cron_pid"
    test "$(cat /var/lib/cron-test/boots)" = "$cron_boots"
fi
ntpd_pid=$(ntpd_process)
"$b/bin/switch-to-configuration" test
ntpd_check 127.0.0.3
test "$(ntpd_process)" != "$ntpd_pid"
ntpd_pid=$(ntpd_process)
"$b/bin/switch-to-configuration" test
test "$(ntpd_process)" = "$ntpd_pid"
directory_check 750 root wheel
test -d "$directory/new"
test "$(readlink -f /run/current-system)" = "$b"
test "$(readlink -f /nix/var/nix/profiles/system)" = "$a"
test "$(cat /boot/nixos/default.conf)" = "$default"
/etc/rc.d/generation_probe check
curl -fsS http://127.0.0.1:8080/ | grep 'generation B'
test "$(/run/current-system/sw/bin/hello)" = 'Hello, world!'
cron_wait b
/etc/rc.d/ntpd stop
ntpd_stopped
"$rebuild" test --store-path "$a"
ntpd_stopped
grep -Fx 'server 127.0.0.2' /etc/ntpd.conf
/etc/rc.d/ntpd start
ntpd_check 127.0.0.2
directory_check 700 daemon daemon
test -d "$directory/new"
if "$b/etc/rc.d/generation_probe" check; then echo 'Removed daemon still running'; exit 1; fi
daemon_pid() {
    ps -axww -o pid=,ppid=,args= | awk '$2 == 1 && $3 ~ "[/]bin[/]nix-daemon$" { print $1; n++ } END { if (n != 1) exit 1 }'
}
old_daemon=$(daemon_pid)
"$rebuild" switch --store-path "$b"
ssh_check_key_only
test "$(hostname)" = generation-b
ifconfig lo0 | grep -F 'inet 192.0.2.22 '
test "$(sysctl -n net.inet.ip.forwarding)" = 1
grep -Fx 'generation B' /etc/generation-test
/etc/rc.d/sensorsd check
NIX_REMOTE=daemon nix-store --check-validity "$b"
new_daemon=$(daemon_pid)
test "$new_daemon" != "$old_daemon"
test "$(readlink -f /run/current-system)" = "$b"
test "$(readlink -f /nix/var/nix/profiles/system)" = "$b"
probe_pid() {
    ps -axww -o pid=,args= | awk '$2 ~ "[/]bin[/]sleep$" && $3 == 12345 { print $1; n++ } END { if (n != 1) exit 1 }'
}
probe_before=$(probe_pid)
"$rebuild" switch --store-path "$fixtures/pending-kernel" > /tmp/pending-switch 2>&1
grep -F 'warning: reboot required (kernel)' /tmp/pending-switch
test "$(cat /etc/generation_probe/settings)" = updated
test "$(probe_pid)" != "$probe_before"
test "$(readlink -f /run/booted-system)" = "$a"
test "$(readlink -f /run/current-system)" = "$(readlink -f "$fixtures/pending-kernel")"
grep -Fx "set image $(readlink -f "$fixtures/pending-kernel")/kernel" /boot/nixos/default.conf
"$rebuild" switch --rollback
test "$(readlink -f /run/current-system)" = "$b"
# Select A explicitly so the later boot rollback has A as its preceding generation.
"$rebuild" switch --store-path "$a"
test "$(daemon_pid)" != "$new_daemon"
NIX_REMOTE=daemon nix-store --check-validity "$a"
test "$(hostname)" = "$initial_hostname"
if ifconfig lo0 | grep -F 'inet 192.0.2.22 '; then exit 1; fi
test "$(sysctl -n net.inet.ip.forwarding)" = "$initial_forwarding"
test ! -e /etc/generation-test
ntpd_check 127.0.0.2
directory_check 700 daemon daemon
test "$(readlink -f /run/current-system)" = "$a"
test "$(readlink -f /nix/var/nix/profiles/system)" = "$a"
test "$(ssh_process)" = "$ssh_pid"
ssh_check_rollback
sqlite3 /var/lib/cron-test/jobs.db "delete from runs where generation = 'a';"
cron_wait a
test "$(sqlite3 /var/lib/cron-test/jobs.db "select count(*) from runs where generation = 'b';")" -gt 0
fetch routing-check.sh
bash "$work/routing-check.sh" "$fixtures" "$a"
for root in /nix/var/nix/gcroots/openbsd-system.*; do test ! -d "$root"; done
echo LIVE_SWITCH_PASS
