# Nix implementation notes

The native VM and reference demo use [native Nix](../pkgs/openbsd/native-nix.nix).
Standalone NixBSD and the minimal bootstrap VM use cross-built Nix.

## OpenBSD port

The [port patches](../pkgs/openbsd/nix/port) handle PTY output, descriptor
cleanup and OpenBSD memory limits. NixBSD supplies the build-user and fork
fixes. With `sandbox = false`, the daemon can still run builds as dedicated
`nixbld` users.

The [runtime overrides](../pkgs/openbsd/nix-runtime-overrides.nix) select
the libc allocator and limit the evaluator stack to 32 MiB. The fork
workaround depends on libc's private `__isthreaded` symbol and needs review
on each OpenBSD update. [OpenBSD report](https://www.mail-archive.com/misc@openbsd.org/msg183368.html)

## Build isolation

The [helper patches](../pkgs/openbsd/nix/hardening) restrict the PTY
supervisor, builder launcher and build-user cleanup process in both modes.
The [experimental sandbox](../pkgs/openbsd/nix/sandbox) adds a chroot and
a routing domain for ordinary builds when enabled. Processes still share the
kernel's PID and System V IPC namespaces. [Configuration and limits](build-isolation.md)

## Cross-built bootstrap

The [native package set](../pkgs/openbsd/package-set.nix) reuses published
seed outputs by store path. When a seed changes, its cross-build derivation
tells Nix how to rebuild it on Linux. The [native stdenv check](../tests/native/package.nix)
rejects references to seed outputs in the final toolchain closure.

The [standalone NixBSD tests](../tests/nixbsd/README.md) exercise the
cross-built system with a temporary C compiler and local HTTPS fixtures.
The [native checks](../tests/native/README.md) validate the rebuilt tools.

## Default Nixpkgs bootstrap

To evaluate the default OpenBSD Nix recipe without nix-openbsd's native
stdenv, run this diagnostic from the project root.

```sh
nix eval --impure -f tests/nixbsd --argstr nixbsd "$(realpath ../nixbsd)" --raw nativeNix.drvPath
```

With Nixpkgs `aa994752b268`, evaluation recurses through the initial stdenv,
xz, libtool, file and coreutils. This is separate from the cross-built VM.
The FreeBSD recipe evaluates with packaged Clang and libc. This check only
evaluates the derivation. In the standalone OpenBSD VM, Nix warns that the
32 MiB stack limit is below its requested 60 MiB.

The [removed OpenBSD port](https://github.com/openbsd/ports/commit/7f027d386301a6844d1f4e054b0833943e6a33bd)
used Nix 2.3.16. Its peer-credential fix is upstream; build-system and fetcher
patches do not apply directly to modern Nix.
