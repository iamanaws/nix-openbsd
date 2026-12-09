# Roadmap

## Nix sandbox backend

Native Nix includes an experimental [OpenBSD sandbox backend](build-isolation.md).
Use [`sandbox-packages` and `sandbox-nix`](testing.md#development-runs) for fresh
package and Nix rebuilds. Polish the backend and explore its limits: shared IPC
and process state, domain-0 access, descriptor inheritance and cleanup under
repeated cancellation. Keep the sandbox opt-in. Shared kernel state and routing
domains impose [platform limits](build-isolation.md#limits).

## Host validation and arm64 OpenBSD

Validate amd64 guest boot, networking, cache commands and persistence on ARM
Linux and Apple Silicon hardware. The [launchers evaluate](vm.md#hosts), but
hardware runs are pending.

Defer native arm64 OpenBSD until amd64 and the host launchers are stable.
It needs its own bootstrap, stdenv, AArch64 LLVM, Nix, kernel and EFI loader.
Share sources, build separate outputs, and validate packages, services, updates
and rollback before publishing a release. Preserve amd64 release pins.

## OpenBSD upgrades

Check cache coverage on a fresh builder before updating the builder pin.

The [7.9 errata registry](../pkgs/openbsd/errata/7.9.json) still has pending
libc, libutil and daemon fixes. Check programs that need relinking before
extending 7.9 support beyond the upgrade and rollback tests.

Before shipping X on 8.0, update the X server, libXfont2 and libfontenc
for [advisories 010 and 020](https://www.openbsd.org/errata80.html).

Review device nodes, persistent service data and disk bootloader changes
before supporting another release. Run the [managed upgrade and rollback
test](testing.md#managed-release-upgrades) for each release pair.

Validate the [pinned snapshot](development.md#openbsd-current) with its
native bootstrap before offering it for deployment.

## Language toolchains

Test each toolchain on native OpenBSD with its upstream suite and a package
that has dependencies.

1. Test Zig's self-hosted x86_64 backend on stock OpenBSD with indirect branch
   tracking (IBT). The native LLVM build and ncdu pass with IBT enabled.
2. Build GHC and test a Haskell package with Cabal. The OpenBSD 8.0 GHC
   bootstrap compiler has compiled, linked and run a program using `containers`
   and `Cabal-syntax`.
3. Run the full upstream test suites for Rust, Cargo, Ruby and PHP.

## Native bootstrap

The [final stdenv](../pkgs/openbsd/native-packages.nix) rejects references to
the cross-built seed.

1. Test the seed on its own in OpenBSD before building the native stages.
   Compile and run C and C++ programs, then build GNU Hello with the seed
   tools. Nixpkgs has a [standalone seed test](https://github.com/NixOS/nixpkgs/blob/478c8314389ef60a6286b825d8ab363ab62f73bd/pkgs/stdenv/linux/test-bootstrap-tools.nix).
2. Check which compiler built the libc, shell and core tools selected by the
   final stage. A build-time dependency can leave no trace in the output.
   The [Linux stdenv](https://github.com/NixOS/nixpkgs/blob/478c8314389ef60a6286b825d8ab363ab62f73bd/pkgs/stdenv/linux/default.nix)
   checks compiler provenance and limits the final runtime closure.
3. Inventory the final stdenv's runtime dependencies and use
   `allowedRequisites` to catch unexpected additions at build time.

## Existing installations

Extend the tested single-user [Nix bootstrap](installation.md) with native
multi-user daemon integration. Add selected-service activation using `rc.d`
on the stock base. Develop and test an in-place conversion that preserves
existing filesystems and keeps stock OpenBSD available as a boot option.
Reproduce and fix the single-user cache import crash after ENOSPC on a full
stock root filesystem.

## Installation and recovery media

Add an explicit boot menu entry to grow root from a RAM disk. Start with the
managed image layout. Grow and check the unmounted filesystem before booting
the installed system.

## Upstream integration

[Patch review](upstream.md) tracks package and toolchain cleanup.
Keep local NixBSD adapters until FreeBSD evaluation and OpenBSD runtime checks
pass with their replacements.
