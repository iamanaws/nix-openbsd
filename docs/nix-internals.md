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

These historical NixBSD checks run from a workspace containing both repositories:

```sh
nix build path:./nixbsd#openbsd-base.config.nix.package
nix build path:./nixbsd#openbsd-base.vm
OPENBSD_VM_FLAKE="path:$PWD/nixbsd" bash nixbsd/scripts/smoke-test-nix-openbsd-vm.sh
```

The 2026-09-12 run covered local-store and daemon builds as root and bestie:
builder UIDs, evaluation, failure cleanup, PTYs, NARs, signed HTTPS substitution,
Git, concurrent builds and GC. A native C consumer used cross-built TinyCC.
Fixtures use loopback port 18443 and public keys.
`OPENBSD_VM_KEEP_TMP=1` retains logs.
Current [native checks](../tests/native/README.md) validate the rebuilt tools.

## Default Nixpkgs bootstrap

At the pinned Nixpkgs revision, its default OpenBSD Nix recipe fails ncurses
evaluation because `stdenv.cc.libc` is null. It expects `/usr` tools; this
project supplies a native stdenv. From the same workspace:

```sh
bash nixbsd/scripts/check-nix-openbsd-native.sh
```

The FreeBSD recipe evaluates with packaged Clang and libc; this check does not
build it. The standalone base image also reports stack-limit and initial-GC-heap
login warnings.

The [removed OpenBSD port](https://github.com/openbsd/ports/commit/7f027d386301a6844d1f4e054b0833943e6a33bd)
used Nix 2.3.16. Its peer-credential fix is upstream; build-system and fetcher
patches do not apply directly to modern Nix.
