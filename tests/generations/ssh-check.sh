# Keep an authenticated connection across activation and probe fresh logins separately.
ssh_dir=$(mktemp -d)
ssh_client=(ssh -F /dev/null -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new
    -o UserKnownHostsFile="$ssh_dir/known_hosts" -o IdentitiesOnly=yes)
ssh_host=bestie@127.0.0.1

ssh_password() {
    SSH_ASKPASS="$ssh_dir/askpass" SSH_ASKPASS_REQUIRE=force \
        "${ssh_client[@]}" -o PreferredAuthentications=password "$@"
}

ssh_existing() {
    # A lost control socket must fail even if a fresh login would succeed.
    "${ssh_client[@]}" -S "$ssh_dir/socket" -o ProxyCommand=false "$ssh_host" "$@"
}

ssh_setup() {
    printf '#!/bin/sh\necho toor\n' > "$ssh_dir/askpass"
    chmod 700 "$ssh_dir/askpass"
    ssh_password -M -S "$ssh_dir/socket" -fN "$ssh_host"
    ssh-keygen -q -t ed25519 -N '' -f "$ssh_dir/key"
    ssh_existing 'umask 077 && mkdir -p ~/.ssh && cat >> ~/.ssh/authorized_keys' < "$ssh_dir/key.pub"
}

ssh_check_key_only() {
    test "$(ssh_existing id -un)" = bestie
    test "$("${ssh_client[@]}" -i "$ssh_dir/key" -o BatchMode=yes "$ssh_host" id -un)" = bestie
    if ssh_password "$ssh_host" true 2>"$ssh_dir/denied"; then
        echo 'Password login still succeeds' >&2
        return 1
    fi
    grep -F 'Permission denied (publickey)' "$ssh_dir/denied"
}

ssh_check_rollback() {
    test "$(ssh_existing id -un)" = bestie
    test "$(ssh_password "$ssh_host" id -un)" = bestie
    "${ssh_client[@]}" -S "$ssh_dir/socket" -O exit "$ssh_host"
    rm -rf "$ssh_dir"
}
