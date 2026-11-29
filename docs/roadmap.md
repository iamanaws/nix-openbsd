# Roadmap

## Nix sandbox backend

Native Nix 2.35.2 includes an opt-in [OpenBSD sandbox backend](build-isolation.md).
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

OpenBSD 8.0 is the [validated baseline](status.md). Check the 7.9-to-8.0 path
separately against [upgrade notes](https://www.openbsd.org/faq/upgrade80.html)
and [errata](https://www.openbsd.org/errata80.html). The project uses release
sources; difftime and kernel Clang backports are removed, while the private
semaphore fix remains.

Track verified source errata in the Nix package set and rebuild affected store
outputs; stock `syspatch` cannot update them. Define and test a release upgrade
transition before supporting managed major upgrades. See
[maintenance ownership](installation.md#maintain-a-nix-managed-base).

## Existing installations

Extend the tested single-user [Nix bootstrap](installation.md) with native
multi-user daemon integration. Add selected-service activation using `rc.d`
without replacing the stock base. Full conversion needs disk/account/configuration
inventory, conflict checks, recovery and a separate boot handoff.
Reproduce and fix the single-user cache import crash after ENOSPC on a full
stock root filesystem.

## Installation and recovery media

Build an installer ISO using OpenBSD's `bsd.rd`. Let the user partition and
mount the target with OpenBSD tools, then install a prebuilt system closure.

Add an explicit boot menu entry to grow root from a RAM disk. Start with the
managed image layout. Grow and check the unmounted filesystem before booting
the installed system.

## Upstream integration

[Patch review](upstream.md) tracks package and toolchain cleanup.
Keep local NixBSD adapters until FreeBSD evaluation and OpenBSD runtime checks
pass with their replacements.

The [local generation manager](../modules/system/generations.nix) handles supported
live changes. The inherited `system.switch.enable` stays disabled until OpenBSD
service ordering and checks have separate validation.

## Physical hardware

Verify networking, persistence, generation updates and rollback on hardware.
Test both offline and network updates.
