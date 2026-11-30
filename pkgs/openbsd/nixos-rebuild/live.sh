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
    booted=$(readlink -f /run/booted-system)
    test -f "$booted/openbsd-system.json" || die "cannot read the booted configuration"
    jq -e -s 'all(.[]; .version == 1 and (.services | type) == "object" and (.etc | type) == "object")' "$old_meta" "$new_meta" >/dev/null ||
        die "incompatible system metadata"

    local part
    reboot_changes=$(jq -rs '
      def mounts: .boot.fileSystems // {} | with_entries(select(.key == "/" or
        ((.value.options // []) | index("noauto") == null)));
      def bootrc: .boot.rc // {} | del(.rc_info, .rc_startmsgs, .pf);
      .[0] as $a | .[1] as $b | [
        if ($a.boot.console // "com0") != ($b.boot.console // "com0") then "boot console" else empty end,
        if ($a | mounts) != ($b | mounts) then "filesystems" else empty end,
        if ($a | bootrc) != ($b | bootrc) then "boot-time rc settings" else empty end
      ] | join(", ")' "$booted/openbsd-system.json" "$new_meta")
    for part in kernel init; do
        if test "$(readlink -f "$booted/$part")" != "$(readlink -f "$target/$part")"; then
            reboot_changes=${reboot_changes:+$reboot_changes, }$part
        fi
    done
    if test "$action" != switch && test -n "$reboot_changes"; then
        echo "changes that take effect on boot: $reboot_changes" >&2
    fi

    export target
    local plan name operation oneshot
    plan=$(jq -rs '
      def definition: if . != null then {script, flags, rc: (.rc // {}), oneshot: (.oneshot // false)} end;
      def enabled: . != null and .flags != false and .flags != "NO";
      def watched($path): . == $path or startswith($path + "/");
      def effective: if .services.pflogd != null and (.boot.rc.pf == false or .boot.rc.pf == "NO")
        then .services.pflogd.flags = "NO" else . end;
      (.[0] | effective) as $a | (.[1] | effective) as $b |
      [($a.etc + $b.etc) | keys[] | select($a.etc[.] != $b.etc[.])] as $changedFiles |
      ($a.services + $b.services) | keys[] as $name |
      select($name != "sysctl" and $name != "sysctl_lastload") |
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
    state_prepare
    if test -n "$blocked_reason"; then
        echo "Live activation blocked: $blocked_reason." >&2
        if test "$action" != dry-activate; then
            die "use 'nixos-rebuild boot' with this configuration, then reboot"
        fi
    elif test "$action" = dry-activate; then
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
    if ! $policy_replaced && [[ " ${live_oneshots[*]} " == *" ipsec "* ]]; then
        policy_removed=true
        ipsec_command "$old" -d < "$old/etc/ipsec.conf" || return 1
    fi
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
    apply_kernel_settings || return 1
    if [[ " ${live_start[*]} ${live_reload[*]} " == *" network_interfaces "* ]]; then
        network_touched=true
        withdraw_network "$old" "$target" || return 1
    fi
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
            if test "$name" = ipsec; then policy_applied=true; fi
            if test "$name" = pf; then pf_touched=true; fi
            "$target/etc/rc.d/$name" "$command" || return $?
            if test "$name" = ipsec && $policy_replaced && test -n "$old_flows"; then
                ipsec_command "$old" -d <<< "$old_flows" || return 1
            fi
            if ! jq -e --arg name "$name" '.services[$name] | .oneshot == true and .flags != false and .flags != "NO"' "$new_meta" >/dev/null; then
                "$target/etc/rc.d/$name" check || return $?
            fi
        fi
    done < <(service_order "$target")
    if $pf_changed; then
        pf_touched=true
        if ! test -e "$target/etc/pf.conf"; then pfctl -f /dev/null || return 1; fi
        if jq -e '.boot.rc.pf == true or .boot.rc.pf == "YES"' "$new_meta" >/dev/null; then
            set_filter true || return 1
        else
            set_filter false || return 1
        fi
    elif $pf_touched; then
        set_filter "$pf_was_enabled" || return 1
    fi
    if $ttys_changed; then kill -HUP 1 || return 1; fi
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
        if $policy_applied && ! $policy_replaced; then
            ipsec_command "$target" -d < "$target/etc/ipsec.conf" || failed=1
        fi
        if $network_touched; then withdraw_network "$target" "$old" || failed=1; fi
        NIXOS_ACTION=rollback "$old/activate" || failed=1
    fi
    for ((i=${#tuned[@]}-1; i>=0; i--)); do
        if test "$(checked_sysctl -n "${tuned[i]}")" != "${previous_values[i]}"; then
            checked_sysctl "${tuned[i]}=${previous_values[i]}" || failed=1
        fi
    done
    if $hostname_touched; then hostname "$original_hostname" || failed=1; fi
    while IFS= read -r name; do
        if [[ " ${live_oneshots[*]} " == *" $name "* ]] && {
            [[ " ${live_attempted[*]} " == *" $name "* ]] ||
            { test "$name" = network_interfaces && $network_touched; } ||
            { test "$name" = ipsec && $policy_removed; } ||
            { test "$name" = pf && $pf_touched; }
        }; then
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
    if $policy_applied && $policy_replaced && test -n "$new_flows"; then
        ipsec_command "$target" -d <<< "$new_flows" || failed=1
    fi
    if $pf_touched; then
        if ! test -e "$old/etc/pf.conf"; then
            pfctl -f /dev/null || failed=1
        elif [[ " ${live_oneshots[*]} " != *" pf "* ]]; then
            pfctl -f "$old/etc/pf.conf" || failed=1
        fi
        set_filter "$pf_was_enabled" || failed=1
    fi
    if $ttys_changed && $live_activated; then kill -HUP 1 || failed=1; fi
    if test "$failed" != 0; then
        echo "Recovery incomplete. Check services from the console; the previous boot remains available." >&2
    fi
    return "$failed"
}
