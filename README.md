# nix-openbsd

Build packages and configure OpenBSD with Nix, using a
[custom NixBSD branch](https://github.com/iamanaws/nixbsd).
The native amd64 VM includes Nix, a native stdenv and an SMP kernel.
Personal configurations support live updates and rollback.

This is experimental. Builds use separate users; [sandboxing](docs/build-isolation.md)
is opt-in and disabled by default.
See [status and limitations](docs/status.md).

## Quick start

See [Getting started](docs/quickstart.md) to try the VM, install Nix on
OpenBSD, or configure your own system.

On x86_64 Linux with KVM and Nix flakes enabled:

```sh
nix run github:iamanaws/nix-openbsd#native-vm
```

The flake includes `nix-openbsd.cachix.org` as an optional binary cache to save
build time. A trusted cache can supply modified outputs, so only use it if you
trust me.

Log in as `bestie` with password `toor`, then run inside OpenBSD:

```sh
nix run github:iamanaws/nix-openbsd#hello
```

It prints `Hello, world!`. The VM has public test credentials; keep it off
untrusted networks. See [VM details](docs/vm.md) for SSH, shutdown, tagged
releases and experimental ARM Linux/macOS launchers.

## Documentation

| Guide | Contents |
| --- | --- |
| [VM](docs/vm.md) | Hosts, SSH, persistent state and disk images. |
| [Configuration](docs/configuration.md) | Personal systems, live updates and rollback. |
| [Installation](docs/installation.md) | Install Nix on stock OpenBSD. |
| [Networking](docs/networking.md) | DHCP, SLAAC, DNS proposals, routing and VPNs. |
| [Services](docs/services.md) | Directories, doas, local mail and maintenance. |

See [development](docs/development.md) for working on the project.
