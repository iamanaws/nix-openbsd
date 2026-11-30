# Sourced by the generation manager; no changes happen until live_apply is called.
live_started=false
live_done=false
live_activated=false
declare -a live_stop=() live_start=() live_reload=() live_attempted=() live_restore=()
declare -a live_oneshots=() live_new=()

report_services() {
    local verb=$1 list
    shift
    if (($#)); then
        printf -v list '%s, ' "$@"
        echo "$verb the following services: ${list%, }" >&2
    fi
}

live_prepare() {
    old=$(readlink -f /run/current-system)
    old_meta=$old/openbsd-system.json
    new_meta=$target/openbsd-system.json
    jq -e -s 'all(.[]; .version == 1 and (.services | type) == "object" and (.etc | type) == "object")' "$old_meta" "$new_meta" >/dev/null ||
        die "incompatible system metadata"

    test "$(readlink -f "$old/kernel")" = "$(readlink -f "$target/kernel")" || die "kernel changes require boot and reboot"
    test "$(readlink -f "$old/init")" = "$(readlink -f "$target/init")" || die "init changes require boot and reboot"
    # Older generations did not record the default serial console.
    jq -e -s 'map(.boot.console //= "com0") |
      .[0].version == 1 and .[1].version == 1 and .[0].boot == .[1].boot' "$old_meta" "$new_meta" >/dev/null ||
        die "boot or network settings changed; use boot and reboot"
    jq -es '.[0].etc as $a | .[1].etc as $b |
      all("sysctl.conf", "myname", "ttys"; $a[.] == $b[.])' "$old_meta" "$new_meta" >/dev/null ||
        die "system settings changed; use boot and reboot"

    export target
    local plan name operation oneshot
    plan=$(jq -rs '
      def definition: if . != null then {script, flags, rc: (.rc // {}), oneshot: (.oneshot // false)} end;
      def enabled: . != null and .flags != false and .flags != "NO";
      def watched($path): . == $path or startswith($path + "/");
      .[0] as $a | .[1] as $b |
      [($a.etc + $b.etc) | keys[] | select($a.etc[.] != $b.etc[.])] as $changedFiles |
      ($a.services + $b.services) | keys[] as $name |
      $a.services[$name] as $old | $b.services[$name] as $new |
      (($old | definition) != ($new | definition)) as $changed |
      select($changed or any((($old.files // []) + ($new.files // []))[];
        . as $path | any($changedFiles[]; watched($path)))) |
      [$name, (if ($new | enabled | not) then "stop" elif ($old | enabled | not) or ($old.oneshot and ($new.oneshot | not)) then "start"
        elif $new.reload and ($changed | not) then "reload" else "restart" end),
       ($new.oneshot // false)] | @tsv
    ' "$old_meta" "$new_meta") || die "cannot compare service definitions"
    while IFS=$'\t' read -r name operation oneshot; do
        test -n "$name" || continue
        case "$name" in
            network_interfaces|pf|ipsec|sysctl|sysctl_lastload)
                die "$name requires boot and reboot" ;;
        esac
        if test "$operation" = start; then
            # New daemons can require accounts or interfaces created by activation.
            live_new+=("$name")
        elif test "$operation" != stop; then
            check_candidate "$name" "$operation" || die "$name configuration check failed"
        fi
        if jq -e --arg name "$name" '.services[$name] | .oneshot == true and .flags != false and .flags != "NO"' "$old_meta" >/dev/null; then
            live_oneshots+=("$name")
        elif test -x "$old/etc/rc.d/$name" && "$old/etc/rc.d/$name" check >/dev/null 2>&1; then
            if test "$operation" = reload; then
                live_reload+=("$name")
            else
                live_stop+=("$name")
            fi
        fi
        if test "$operation" != stop && { test "$operation" = start || test "$oneshot" = true ||
            [[ " ${live_stop[*]} " == *" $name "* ]]; }; then
            live_start+=("$name")
        fi
    done <<< "$plan"
    if test "$action" = dry-activate; then
        report_services "would stop" "${live_stop[@]}"
        report_services "would reload" "${live_reload[@]}"
        report_services "would start" "${live_start[@]}"
    fi
}

check_candidate() {
    local check
    check=$(jq -r --arg name "$1" '.services[$name].check // ""' "$new_meta") || return 1
    if test -n "$check"; then service_action=$2 bash -euc "$check"; fi
}

service_order() {
    for phase in "$1"/etc/rc.order/*; do
        while read -r command name || test -n "$command"; do
            test "$command" != start_daemon || echo "$name"
        done < "$phase"
    done
}

live_apply() {
    live_started=true
    record "stopping changed services"
    report_services stopping "${live_stop[@]}"
    mapfile -t order < <(service_order "$old")
    for ((i=${#order[@]}-1; i>=0; i--)); do
        name=${order[i]}
        if [[ " ${live_stop[*]} " == *" $name "* ]]; then
            live_restore+=("$name")
            "$old/etc/rc.d/$name" stop || return $?
            if "$old/etc/rc.d/$name" check >/dev/null 2>&1; then
                echo "$name did not stop" >&2
                return 1
            fi
        fi
    done
    echo "activating the configuration..." >&2
    live_activated=true
    record "activating $target"
    NIXOS_ACTION=$action "$target/activate" || return $?
    report_services reloading "${live_reload[@]}"
    report_services starting "${live_start[@]}"
    while IFS= read -r name; do
        if [[ " ${live_start[*]} ${live_reload[*]} " == *" $name "* ]]; then
            local command=start
            if [[ " ${live_reload[*]} " == *" $name "* ]]; then
                command=reload
                # Recheck absolute includes after /etc has changed.
                check_candidate "$name" reload || return 1
            elif [[ " ${live_new[*]} " == *" $name "* ]]; then
                check_candidate "$name" start || return 1
            fi
            live_attempted+=("$name")
            "$target/etc/rc.d/$name" "$command" || return $?
            if ! jq -e --arg name "$name" '.services[$name] | .oneshot == true and .flags != false and .flags != "NO"' "$new_meta" >/dev/null; then
                "$target/etc/rc.d/$name" check || return $?
            fi
        fi
    done < <(service_order "$target")
}

live_recover() {
    local failed=0 name
    record "recovering $old"
    echo "restoring the previous configuration..." >&2
    if $live_activated; then
        mapfile -t order < <(service_order "$target")
        for ((i=${#order[@]}-1; i>=0; i--)); do
            name=${order[i]}
            if [[ " ${live_attempted[*]} " == *" $name "* && " ${live_reload[*]} " != *" $name "* ]] &&
                ! jq -e --arg n "$name" '.services[$n].oneshot == true' "$new_meta" >/dev/null &&
                "$target/etc/rc.d/$name" check >/dev/null 2>&1; then
                "$target/etc/rc.d/$name" stop || failed=1
            fi
        done
        NIXOS_ACTION=rollback "$old/activate" || failed=1
    fi
    while IFS= read -r name; do
        if [[ " ${live_oneshots[*]} " == *" $name "* && " ${live_attempted[*]} " == *" $name "* ]]; then
            "$old/etc/rc.d/$name" start || failed=1
        elif [[ " ${live_reload[*]} " == *" $name "* && " ${live_attempted[*]} " == *" $name "* ]]; then
            if "$old/etc/rc.d/$name" check >/dev/null 2>&1; then
                "$old/etc/rc.d/$name" reload || failed=1
            else
                "$old/etc/rc.d/$name" start || failed=1
            fi
        elif [[ " ${live_restore[*]} " == *" $name "* ]]; then
            "$old/etc/rc.d/$name" start || failed=1
            "$old/etc/rc.d/$name" check || failed=1
        fi
    done < <(service_order "$old")
    if test "$failed" != 0; then
        echo "Recovery incomplete. Check services from the console; the previous boot remains available." >&2
    fi
    return "$failed"
}
