# rc starts these settings from scratch at boot. A live switch must also
# withdraw configuration owned by the previous generation.
blocked_reason=
network_touched=false
policy_removed=false
policy_applied=false
policy_replaced=false
pf_changed=false
pf_touched=false
pf_was_enabled=false
hostname_touched=false
ttys_changed=false
declare -a tuned=() previous_values=()

# OpenBSD sysctl reports some rejected writes on stderr with exit status zero.
checked_sysctl() {
    local message status=0
    { message=$(sysctl "$@" 2>&1 >&3) || status=$?; } 3>&1
    if test -n "$message"; then echo "$message" >&2; return 1; fi
    return "$status"
}

sysctl_settings() {
    if test -f "$1/etc/sysctl.conf"; then
        jq -Rn '[inputs | capture("^[ \\t]*(?<key>[a-zA-Z0-9_.-]+)=(?<value>[^# \\t]*)")] |
          from_entries' < "$1/etc/sysctl.conf"
    else
        echo '{}'
    fi
}

state_prepare() {
    local keys key level
    old_knobs=$(sysctl_settings "$old") || return 1
    new_knobs=$(sysctl_settings "$target") || return 1
    keys=$(jq -nr --argjson a "$old_knobs" --argjson b "$new_knobs" '
      ($a + $b) | keys[] | select($a[.] != $b[.])') || return 1
    sysctl_changes=()
    while IFS= read -r key; do
        test -n "$key" || continue
        [[ "$key" =~ ^[A-Za-z0-9_.-]+$ ]] || die "invalid sysctl name: $key"
        case "$key" in
        kern.securelevel) blocked_reason="changing the securelevel can prevent rollback"; return ;;
        ddb.console|ddb.panic|machdep.allowaperture|hw.allowpowerdown|kern.allowkmem|kern.utc_offset|net.inet.ip.sourceroute|machdep.kbdreset)
            level=$(checked_sysctl -n kern.securelevel) || return 1
            if ((level >= 1)); then
                blocked_reason="$key is restricted at multi-user securelevel"
                return
            fi ;;
        esac
        if ! jq -e --arg k "$key" 'has($k)' <<< "$new_knobs" >/dev/null &&
            ! test -f "/run/.openbsd-sysctl/$key"; then
            blocked_reason="the boot default for $key is unknown"
            return
        fi
        checked_sysctl -n "$key" >/dev/null || die "cannot read $key"
        sysctl_changes+=("$key")
        if test "$action" = dry-activate; then echo "would update sysctl $key" >&2; fi
    done <<< "$keys"
    if [[ " ${live_start[*]} ${live_reload[*]} " == *" network_interfaces "* ]]; then
        if ! jq -e '.network != null' "$old_meta" >/dev/null; then
            blocked_reason="the running interface configuration is unknown"
            return
        fi
        local interface
        while IFS= read -r interface; do
            if ! test -r "/run/.openbsd-mtu/$interface"; then
                blocked_reason="the original MTU of $interface is unknown"
                return
            fi
        done < <(jq -rs '((.[0].network.mtu | keys) - (.[1].network.mtu | keys))[]' "$old_meta" "$new_meta")
    fi
    if jq -es '.[0].etc.myname != .[1].etc.myname' "$old_meta" "$new_meta" >/dev/null; then
        original_hostname=$(hostname) || return 1
        if test "$action" = dry-activate; then echo "would update hostname" >&2; fi
    fi
    if jq -es '.[0].etc.ttys != .[1].etc.ttys and
        ((.[1].boot.console // "com0") == (.[2].boot.console // "com0"))' \
        "$old_meta" "$new_meta" "$booted/openbsd-system.json" >/dev/null; then
        ttys_changed=true
        if test "$action" = dry-activate; then echo "would reload terminal definitions" >&2; fi
    fi
    if [[ " ${live_oneshots[*]} " == *" ipsec "* && " ${live_start[*]} ${live_reload[*]} " == *" ipsec "* ]]; then
        # The kernel replaces a flow with the same selector. Keep those flows
        # installed throughout the switch and withdraw only obsolete selectors.
        local from to
        from=$(ipsec_command "$old" -nv < "$old/etc/ipsec.conf") || return 1
        to=$(ipsec_command "$target" -nv < "$target/etc/ipsec.conf") || return 1
        if ! old_flows=$(obsolete_flows "$from" "$to") || ! new_flows=$(obsolete_flows "$to" "$from"); then
            blocked_reason="IPsec cannot replace these security associations atomically"
            return
        fi
        policy_replaced=true
    fi
    if jq -es '.[0].boot.rc.pf != .[1].boot.rc.pf or
        ((.[0].services.pf == null) != (.[1].services.pf == null))' "$old_meta" "$new_meta" >/dev/null; then
        pf_changed=true
    fi
    if $pf_changed || [[ " ${live_start[*]} ${live_reload[*]} " == *" pf "* ]]; then
        level=$(checked_sysctl -n kern.securelevel) || return 1
        if ((level >= 2)); then
            blocked_reason="OpenBSD locks PF rules at securelevel 2"
            return
        fi
        local status
        status=$(pfctl -s info) || return 1
        if [[ "$status" == *"Status: Enabled"* ]]; then pf_was_enabled=true; fi
        if $pf_was_enabled && ! test -e "$old/etc/pf.conf"; then
            die "the active PF rules have no managed configuration to restore"
        fi
    fi
}

apply_kernel_settings() {
    local key value previous
    for key in "${sysctl_changes[@]}"; do
        previous=$(checked_sysctl -n "$key") || return 1
        if ! jq -e --arg k "$key" 'has($k)' <<< "$old_knobs" >/dev/null; then
            install -d -m 0700 /run/.openbsd-sysctl || return 1
            printf '%s\n' "$previous" > "/run/.openbsd-sysctl/$key" || return 1
        fi
        if ! value=$(jq -er --arg k "$key" '.[$k]' <<< "$new_knobs"); then
            value=$(cat "/run/.openbsd-sysctl/$key") || return 1
        fi
        if test "$previous" != "$value"; then
            tuned+=("$key")
            previous_values+=("$previous")
            checked_sysctl "$key=$value" || return 1
        fi
    done
    if [[ -v original_hostname ]]; then
        hostname_touched=true
        value=
        if test -f "$target/etc/myname"; then value=$(cat "$target/etc/myname") || return 1; fi
        hostname "$value" || return 1
    fi
}

withdraw_network() {
    local from=$1 to=$2 iface family address line interfaces info ethernet mtu
    local -a args
    while IFS=$'\t' read -r iface family address _; do
        if ! info=$(ifconfig "$iface" "$family" "$address" -alias 2>&1); then
            [[ "$info" == *"Can't assign requested address"* ]] || { echo "$info" >&2; return 1; }
        fi
    done < <(jq -rs '(.[0].network.addresses - .[1].network.addresses)[] | @tsv' "$from/openbsd-system.json" "$to/openbsd-system.json")
    while IFS=$'\t' read -r -a args; do
        if ! info=$(route -n delete "${args[@]}" 2>&1); then
            [[ "$info" == *"not in table"* || "$info" == *"No such process"* ]] || { echo "$info" >&2; return 1; }
        fi
    done < <(jq -rs '(.[0].network.gateways - .[1].network.gateways)[] | @tsv' "$from/openbsd-system.json" "$to/openbsd-system.json")
    while IFS= read -r iface; do
        read -r mtu < "/run/.openbsd-mtu/$iface" && ifconfig "$iface" mtu "$mtu" || return 1
    done < <(jq -rs '((.[0].network.mtu | keys) - (.[1].network.mtu | keys))[]' "$from/openbsd-system.json" "$to/openbsd-system.json")
    interfaces=$(ifconfig -a) || return 1
    while IFS= read -r line; do
        [[ "$line" =~ ^([^[:space:]:]+):[[:space:]]flags= ]] || continue
        iface=${BASH_REMATCH[1]}
        [[ "$iface" == lo[0-9]* ]] && continue
        info=$(ifconfig "$iface") || return 1
        ethernet=false
        [[ "$info" =~ [[:space:]]lladdr[[:space:]] ]] && ethernet=true
        for family in inet inet6; do
            if jq -es --arg f "$family" --arg i "$iface" --argjson ether "$ethernet" '
              def manages: .network[$f] | .enabled and ((.include | index($i)) != null or
                (.all and $ether and (.exclude | index($i)) == null));
              (.[0] | manages) and (.[1] | manages | not)' "$from/openbsd-system.json" "$to/openbsd-system.json" >/dev/null; then
                args=(-autoconf)
                if test "$family" = inet6; then args+=(-temporary); fi
                ifconfig "$iface" "$family" "${args[@]}" || return 1
            fi
        done
    done <<< "$interfaces"
}

clear_pf_config() {
    # Reset stages interface flags. The rules transaction commits them
    # without loading /etc/pf.os, which activation may have removed.
    pfctl -q -F osfp && pfctl -q -F Reset && pfctl -q -F rules
}

set_filter() {
    local want=$1 status
    status=$(pfctl -s info) || return 1
    if [[ "$status" == *"Status: Enabled"* ]]; then
        if ! "$want"; then pfctl -d || return 1; fi
    elif "$want"; then pfctl -e || return 1
    fi
}

ipsec_command() {
    local system=$1
    shift
    local -a args
    mapfile -d '' -t args < <(jq -j '(.ipsecCommand // [])[] | ., "\u0000"' "$system/openbsd-system.json")
    if ((${#args[@]} == 0)); then args=("$system/sw/bin/ipsecctl"); fi
    "${args[@]}" "$@" -f -
}

obsolete_flows() {
    local line selector pass field
    local -A flows=([source]="$1" [destination]="$2") retained=()
    for pass in destination source; do
        while IFS= read -r line; do
            test -n "$line" || continue
            [[ "$line" == "flow "* ]] || return 1
            # ipsecctl -nv expands macros and prints direction, protocol, addresses
            # and ports before the optional tunnel endpoints and policy attributes.
            selector=${line#flow * }
            for field in local peer srcid dstid type; do selector=${selector%%" $field "*}; done
            if test "$pass" = destination; then
                retained["$selector"]=1
            elif [[ ! -v retained["$selector"] ]]; then
                printf '%s\n' "$line"
            fi
        done <<< "${flows[$pass]}"
    done
}
