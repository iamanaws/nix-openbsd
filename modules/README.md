# OpenBSD modules

Native configurations use `lib.mkNativeSystem` from this flake.
The [template](../templates/native-system) supplies native packages and the
generation manager; choose services in `configuration.nix`.
See [service usage](../docs/services.md) and [networking](../docs/networking.md)
for options, examples and precautions.

With NixBSD’s `lib.nixbsdSystem` on OpenBSD, import
`nix-openbsd.nixosModules.services` and apply the [OpenBSD package overlay](../overlays/openbsd.nix).

[OpenBSD integration](system/openbsd.nix) supplies PF defaults, DHCP, SLAAC,
MTU and IPv6 routes. It applies only to OpenBSD; the adapters remain local pending
upstream compatibility checks. See [upstream work](../docs/upstream.md).

## Live service updates

Declaring an rc.d service is enough for `nixos-rebuild switch` to start,
stop or restart it. Changes to its command, flags, `/etc/<service>.conf` or
files under `/etc/<service>/` trigger an update. A config file passed by Nix
store path is already part of the command. For example, a service named
`tor` automatically picks up changes to `/etc/tor/torrc`.

A module can declare other configuration paths or request a reload alongside
its service. Set `reload = true` when rc.d can tell a running daemon to reread
its configuration. Changes to the daemon command or flags still require a
restart. For example:

```nix
{
  openbsd.system.services.feedreader = {
    files = [ "feeds/settings.toml" ];
    reload = true;
  };
}
```

The optional `check` setting takes shell code. For example, the unwind module
sets it to run its parser against the new generation:

```nix
{ config, ... }:
{
  openbsd.system.services.unwind.check =
    ''${config.services.unwind.package}/bin/unwind -n -f "$target/etc/unwind.conf"'';
}
```

A nonzero exit status fails activation.
For a newly enabled service, the check runs after activation creates its users
and directories and before rc.d starts it.
