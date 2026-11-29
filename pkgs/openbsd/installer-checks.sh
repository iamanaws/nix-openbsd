#!/bin/sh

set -e

if [ "$(uname -s)" != OpenBSD ] || [ "$(uname -r)" != 8.0 ] || [ "$(uname -m)" != amd64 ]; then
    echo "This archive requires OpenBSD 8.0/amd64." >&2
    exit 1
fi

if [ "$(id -u)" -eq 0 ]; then
    echo "Run the single-user installer as the user who will own /nix." >&2
    exit 1
fi

if [ -e /nix/var/nix/db/db.sqlite ]; then
    echo "An existing Nix store was found. Use its package manager to update Nix." >&2
    exit 1
fi

for argument do
    if [ "$argument" = --daemon ]; then
        echo "This archive supports --no-daemon only; rc.d integration is not available yet." >&2
        exit 1
    fi
done

# The project flake supplies the native package set.
export NIX_INSTALLER_NO_CHANNEL_ADD=1
