# Roadmap

## Language toolchains

Run the full upstream test suites for GHC, Cabal, cabal-install, Rust,
Cargo, Ruby and PHP on native OpenBSD. Test each toolchain with a package
that has dependencies.

Teach libunwind to [unwind signal frames](upstream.md#openbsdamd64-signal-frames)
on OpenBSD/amd64.

## Release validation

Run [all suites](testing.md) on the release candidate, including `native`,
`sandbox-packages` and `sandbox-nix`. Check the
[release cache](development.md#cache-maintenance) on a fresh builder before
updating the builder pin.
Test installation, upgrade and rollback on a VM and on amd64 hardware.

## Bootstrap downloads

After the next toolchain rebuild, verify that a fresh guest can complete
a cold upgrade on the default 4 GiB disk with the new cache.

## Nix sandbox backend

Native Nix includes an experimental [OpenBSD sandbox backend](build-isolation.md).
Use [`sandbox-packages` and `sandbox-nix`](testing.md#development-runs) for fresh
package and Nix rebuilds. Check shared IPC and process state, domain-0
access, descriptor inheritance and cleanup under repeated cancellation.
Keep the sandbox opt-in. Shared kernel state and routing domains impose
[platform limits](build-isolation.md#limits).

## Existing installations

After the r5 upgrade, migrate the last managed host with a real `/bin`
directory. Preserve any extra files and replace the directory with a
symlink to `usr/bin` during maintenance. Before removing the
[`binsh` override](../modules/system/openbsd.nix), verify that `/bin/sh`
and `/usr/bin/sh` resolve to the same executable after reboot and rollback.

Turn the [stock daemon trial](installation.md#experimental-daemon-trial)
into a multi-user installer. Add selected-service activation using `rc.d`
on the stock base. Develop and test an in-place conversion that preserves
existing filesystems and keeps stock OpenBSD available as a boot option.
Investigate the earlier crash after ENOSPC if it recurs. Single-user imports
recovered on Nix 2.36.0 and 2.36.1 in the 4 GiB VM test.

## Installation and recovery media

Add an explicit boot menu entry to grow root from a RAM disk. Start with the
managed image layout. Grow and check the unmounted filesystem before booting
the installed system.

## OpenBSD upgrades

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

## Host validation and arm64 OpenBSD

Validate amd64 guest boot, networking, cache commands and persistence on ARM
Linux and Apple Silicon hardware. The [launchers evaluate](vm.md#hosts), but
hardware runs are pending.

Defer native arm64 OpenBSD until amd64 and the host launchers are stable.
It needs its own bootstrap, stdenv, AArch64 LLVM, Nix, kernel and EFI loader.
Share sources, build separate outputs, and validate packages, services, updates
and rollback before publishing a release. Preserve amd64 release pins.

## Upstream integration

Move the [native bootstrap](upstream.md#native-openbsd-bootstrap) to Nixpkgs
so `nixpkgs#hello` builds and runs on OpenBSD/amd64 without overlays.

Move system integration to [NixBSD](upstream.md#nixbsd). Remove local
adapters once their replacements pass FreeBSD evaluation and OpenBSD
runtime checks.
