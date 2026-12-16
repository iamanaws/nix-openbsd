# Sourced by phase.sh after the first boot into generation A.
check_selection "$a" "$a"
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
ntpd_pid=$(service_pid ntpd)
fetch cron-check.sh
source "$work/cron-check.sh"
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
test "$(service_pid ntpd)" = "$ntpd_pid"
directory_check 700 daemon daemon
default=$(cat /boot/nixos/default.conf)
"$b/bin/switch-to-configuration" dry-activate
check_selection "$a" "$a"
directory_check 700 daemon daemon
test ! -e "$directory/new"
test "$(service_pid ntpd)" = "$ntpd_pid"
for failure in invalid invalid-sshd invalid-ntpd invalid-cron failed-start failed-ntpd-start failed-activation failed-directories; do
    ntpd_pid=$(service_pid ntpd)
    expect_failure "$rebuild" switch --store-path "$fixtures/$failure"
    check_selection "$a" "$fixtures/$failure" "$default"
    directory_check 700 daemon daemon
    test "$(cat "$directory/blocker")" = blocker
    /etc/rc.d/httpd check
    curl -fsS http://127.0.0.1:8080/ | grep NixBSD
    ntpd_check 127.0.0.2
    case "$failure" in
        invalid*) test "$(service_pid ntpd)" = "$ntpd_pid" ;;
        failed-ntpd-start) ntpd_changed "$ntpd_pid" ;;
    esac
done
"$rebuild" boot --store-path "$a"
touch /run/cron-fail-reload
expect_failure "$b/bin/switch-to-configuration" test
check_selection "$a" "$a" "$default"
test "$(service_pid cron)" = "$cron_pid"
test "$(cat /var/lib/cron-test/boots)" = "$cron_boots"
ntpd_pid=$(service_pid ntpd)
"$b/bin/switch-to-configuration" test
ntpd_check 127.0.0.3
ntpd_changed "$ntpd_pid"
ntpd_pid=$(service_pid ntpd)
"$b/bin/switch-to-configuration" test
test "$(service_pid ntpd)" = "$ntpd_pid"
directory_check 750 root wheel
test -d "$directory/new"
check_selection "$b" "$a" "$default"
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
expect_failure "$b/etc/rc.d/generation_probe" check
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
check_selection "$b" "$b"
probe_pid() {
    ps -axww -o pid=,args= | awk '$2 ~ "[/]bin[/]sleep$" && $3 == 12345 { print $1; n++ } END { if (n != 1) exit 1 }'
}
probe_before=$(probe_pid)
"$rebuild" switch --store-path "$fixtures/pending-kernel" > /tmp/pending-switch 2>&1
grep -F 'warning: reboot required (kernel)' /tmp/pending-switch
test "$(cat /etc/generation_probe/settings)" = updated
probe_after=$(probe_pid)
test "$probe_after" != "$probe_before"
test /run/booted-system -ef "$a"
check_selection "$fixtures/pending-kernel" "$fixtures/pending-kernel"
grep -Fx "set image $(readlink -f "$fixtures/pending-kernel")/kernel" /boot/nixos/default.conf
"$rebuild" switch --rollback
check_selection "$b" "$b"
# Select A explicitly so the later boot rollback has A as its preceding generation.
"$rebuild" switch --store-path "$a"
restored_daemon=$(daemon_pid)
test "$restored_daemon" != "$new_daemon"
NIX_REMOTE=daemon nix-store --check-validity "$a"
test "$(hostname)" = "$initial_hostname"
excludes 'inet 192.0.2.22 ' ifconfig lo0
test "$(sysctl -n net.inet.ip.forwarding)" = "$initial_forwarding"
test ! -e /etc/generation-test
ntpd_check 127.0.0.2
directory_check 700 daemon daemon
check_selection "$a" "$a"
test "$(ssh_process)" = "$ssh_pid"
ssh_check_rollback
cron_rollback
fetch routing-check.sh
bash "$work/routing-check.sh" "$fixtures" "$a"
for root in /nix/var/nix/gcroots/openbsd-system.*; do test ! -d "$root"; done
echo LIVE_SWITCH_PASS
