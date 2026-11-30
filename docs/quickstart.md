# Getting started

`nix-openbsd` provides native Nix packages and a configurable OpenBSD system.
The tested guest and installer target OpenBSD 8.0 on amd64.

| I want to… | Start here |
| --- | --- |
| Try OpenBSD and Nix in a VM | [Boot the VM](#boot-the-vm) |
| Use Nix packages on an existing OpenBSD machine | [Install single-user Nix](#install-single-user-nix) |
| Install a Nix-managed OpenBSD machine | [Install on disk](installation.md#install-a-managed-system) |
| Build an OpenBSD system with my own settings | [Configure a system](#configure-a-system) |

## Boot the VM

On x86_64 Linux with Nix flakes and KVM available, run:

```sh
nix run github:iamanaws/nix-openbsd#native-vm
```

Log in as `bestie` with password `toor`. Inside the VM, try a native package:

```sh
nix run github:iamanaws/nix-openbsd#hello
```

The VM has public test credentials. For SSH, shutdown, state, and other hosts,
see the [VM guide](vm.md).

## Install single-user Nix

On stock OpenBSD 8.0/amd64, use the single-user installer to add Nix while
OpenBSD continues to manage the base system. The [installation guide](installation.md#install-nix-alongside-the-stock-system)
has the direct download, checksum, and installation steps.

## Configure a system

From a new directory, initialize the native system template:

```sh
nix flake init -t github:iamanaws/nix-openbsd#native-system
```

Edit `configuration.nix` to choose packages, services, and networking. The
[configuration guide](configuration.md) covers building a VM or raw disk image,
updates, and rollback. For hardware, see [USB boot](vm.md#physical-usb-boot).
