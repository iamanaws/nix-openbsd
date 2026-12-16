set -E
cron_failure() {
    trap - ERR
    tail -n 20 /var/cron/log >&2 || true
    ls -ld /var/lib/cron-test >&2 || true
    exit "$1"
}
trap 'cron_failure "$?"' ERR
cron_pid=$(service_pid cron)
cron_boots=$(cat /var/lib/cron-test/boots)
test "$cron_boots" = boot
test ! -L /etc/crontab
test "$(stat -c %a /etc/crontab)" = 600
cron_timeout=90
if [[ $suite == cron-fallback ]]; then
    if command -v cronctl; then echo "Unexpected cronctl"; exit 1; fi
    cron_timeout=150
fi

cron_rollback() {
    sqlite3 /var/lib/cron-test/jobs.db "delete from runs where generation = 'a';"
    cron_wait a
    test "$(sqlite3 /var/lib/cron-test/jobs.db "select count(*) from runs where generation = 'b';")" -gt 0
}

cron_wait() {
    # Automatic reload happens after scheduling, so the first job can need another tick.
    deadline=$((SECONDS + cron_timeout))
    while ! sqlite3 -readonly /var/lib/cron-test/jobs.db "select generation from runs where generation = '$1';" 2>/dev/null | grep -q "$1"; do
        test "$SECONDS" -lt "$deadline" || { echo "Cron job $1 did not run"; return 1; }
        sleep 1
    done
    test "$(service_pid cron)" = "$cron_pid"
    test "$(cat /var/lib/cron-test/boots)" = "$cron_boots"
    test "$(sqlite3 /var/lib/cron-test/jobs.db 'select distinct uid from runs;')" = "$(id -u daemon)"
}
cron_wait a

if [[ $suite == cron-fallback ]]; then
    nixos-rebuild switch --store-path "$b"
    check_selection "$b" "$b"
    cron_wait b
    nixos-rebuild switch --rollback
    check_selection "$a" "$a"
    cron_rollback
    echo CRON_FALLBACK_PASS
    return
fi

# Check system syntax without changing either the scheduler or user crontabs.
cat > "$work/crontab" <<'EOF'
# Environment assignments, named ranges, steps, flags and special schedules.
MAILTO = ""
SHELL=/bin/sh
*/5 1-3 * Jan,Dec Mon-Fri daemon -q -n true
@reboot daemon true
@hourly root true
EOF
cronctl check "$work/crontab"
for line in \
    '60 * * * * daemon true' \
    '* 24 * * * daemon true' \
    '* * 32 * * daemon true' \
    '* * * 13 * daemon true' \
    '* * * * 8 daemon true' \
    '@unknown daemon true' \
    '* * * * * nonexistent-cron-test-user true' \
    '* * * * * daemon -x true' \
    '* * * * * daemon'; do
    printf '%s\n' "$line" > "$work/crontab"
    expect_failure cronctl check "$work/crontab"
done
printf '* * * * * daemon true' > "$work/crontab"
expect_failure cronctl check "$work/crontab"
echo CRON_PARSER_PASS
