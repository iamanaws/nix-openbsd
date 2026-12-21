# Status and limitations

Recorded VM runs validate the native stdenv, Nix 2.36.0, packages and SMP kernel
on amd64 OpenBSD 8.0. Native runtime closures contain no declared bootstrap seed
outputs. EFI remains cross-built.

Fresh-image boot and reboot passed on 2026-10-25, including all 11 configured
services, console/SSH login, HTTPS, a regular-user build and store integrity.
Generation checks passed live updates, failed-update recovery, rollback, GC and
boot-console recovery. Local mail and maintenance passed all five generation
phases on 2026-10-27.

See [tests](testing.md) for workflow coverage and [VM hosts](vm.md#hosts) for
launcher validation.

## Recorded suite results

These are saved run results, not a new full-suite validation on every commit.
A cached test can reuse their outputs.

| Component | Result and scope |
| --- | --- |
| [Bootstrap seed](bootstrap.md) | On 2026-12-16 the seed compiler built a C program and a C++ exception test in an OpenBSD VM. Both ran successfully. GNU Hello passed five tests, skipped two and ran after installation. |
| Hardware update | An encrypted amd64 system booted the selected generation and a previous one. SSH, the Nix daemon and home-directory persistence checks passed. |
| [Cache upgrade](testing.md#additional-checks) | A fresh `openbsd-8.0` VM rebuilt `native-system` at `52a9be1` on 2026-12-01. After evaluation, Nix fetched 106 paths and ran 45 local assembly steps. The resulting store path passed verification. |
| Nix 2.35.2 | All 14 components rebuilt inside the sandbox on 2026-10-31. The self-hosted closure excludes the baseline components; native runtime, signed-cache, GC and local/user PTY checks passed. The compiler and kernel were reused. |
| Nix 2.36.0 | All 14 components rebuilt in the sandbox on amd64. On 2026-12-04 the rebuilt Nix passed native runtime, signed-cache, GC, local and daemon PTY, isolation and all 11 package and workflow checks. |
| Nix upgrade | An offline OpenBSD 8.0 VM upgraded from Nix 2.35.6 to 2.36.0 and rolled back. Regular-user builds passed on all three boots. An encrypted installation with Nix 2.36.0 also passed a cold boot. |
| [Nix sandbox](build-isolation.md) | Rebuilt Nix passed all 38 isolation groups, including reboot recovery, on 2026-10-30. Self-hosted Nix passed all 37 runtime groups on 2026-10-31, covering filesystem/network isolation, compiler consumers, resource limits and lifecycle cleanup. |
| Managed Nix daemon | Boot, rc.d restart, live switching, failed-activation recovery and rollback passed on 2026-10-31. Two fresh batches of all 11 package/workflow projects passed through the configured daemon with four concurrent builds. Cancellation/retry, detached-process and IPC cleanup, expected failures, restart and reboot recovery also passed, with no new cleanup leftovers at 14 checkpoints. |
| [Raw disk export](vm.md#raw-disk-export) | GPT/disklabel checks, QCOW2 byte comparison and direct raw UEFI/KVM boot passed on 2026-10-31. Raw-backed fresh/restart checks passed services, regular-user package/cache commands, Python/SQLite consumers, HTTP/SSH and persistence. Direct USB boot reached console login on hardware. |
| [Personal images](configuration.md#build-images) | The template system built as bestie and copied over SSH on 2026-11-01. Its 24 GiB image passed layout and raw/QCOW2 comparison checks, direct UEFI boot/reboot, services, installed packages, a fresh regular-user Nix build, store verification and persistence. |
| Compact image | A personal system with a 4 GiB root produced a 4.07 GiB raw image on 2026-11-02 (368 MiB with gzip). UEFI/KVM boot/reboot, keyboard login, DUID mounts, five services, a fresh regular-user build, store verification and persistence passed. The public flake's Hello command also passed, leaving about 678 MiB available after fetching its evaluation inputs. |
| Offline generation update | A USB-backed VM imported a compressed closure on 2026-11-29. The update booted with the configured keymap and DHCP DNS. Rollback preserved a test file. |
| Base errata | An amd64 VM rejected a truncated update, switched offline to the patched `isakmpd` and booted it. Persistent rollback restored the old daemon. The SSH host keys and a home-directory file survived both boots. |
| [8.0 userland errata](../pkgs/openbsd/errata/8.0.json) | LibreSSL 4.4.1 and zlib 1.4 include fixes 013 and 011. Nix supplies the CA bundle and time zone data covered by 005. The headless closure excludes NSD and Xenocara. NSD 4.15.4 includes fix 002 and passed a native zone check with dnstap disabled. |
| Trust and time zones | An 8.0 VM switched to a generation with a local CA and a different time zone, then rolled back. Certificate verification and local time followed the selected generation. Named zones observed daylight saving time. |
| Errata refresh | Linux and OpenBSD produced identical registries. An amd64 VM booted the cross-built kernel with 15 errata and passed SSH, Nix daemon and store checks. |
| [Managed release upgrade](testing.md#managed-release-upgrades) | An offline amd64 VM upgraded from 7.9 to the rebuilt 8.0 system and rolled back to 7.9. SSH and the Nix daemon ran on all three boots. Each generation built a fresh derivation, and a file created on 7.9 survived both transitions. |
| Development snapshot | An amd64 KVM guest booted the source-built `-current` kernel and ran ksh with the matching libc. The native compiler and Nix bootstrap are pending. |
| Libc resolver | Cross and native amd64 linkage checks passed with the patched bootstrap libc. Both static and dynamic resolver probes ran with the rebuilt toolchain. |
| [Stock-host bootstrap](installation.md) | The 47 MiB single-user archive installed on official OpenBSD 8.0/amd64 on 2026-11-02 with a separate `/nix` filesystem. Public-flake/cache Hello, a fresh unprivileged build, store verification and installer refusal checks passed. Kernel, boot/base files and the login profile retained their checksums before stock updates. All five available official syspatches installed; Nix, cached Hello, store verification and the build output passed after reboot. |
| Keyboard and storage boot | The `pc0` image passed UEFI/KVM boot and reboot with SATA/AHCI and NVMe disks on 2026-11-01. Root and regular-user keyboard login, `ttyC0`/`ttyC1` switching, root/EFI mounts, services, fresh regular-user Nix builds and persistence passed. |
| [Disk IDs](configuration.md#build-images) | A DUID-configured image passed six UEFI/KVM boots on 2026-11-02, moving the system disk from `sd1` to `sd0` and back with both SATA/AHCI and NVMe. Root/EFI mounts, five services, fresh regular-user Nix builds, boot-generation selection and persistence passed. Both unrelated disks remained unchanged. |
| Console updates | Native generations passed six UEFI/KVM boots on 2026-11-02. Keyboard login, `pc0` live updates and rollback, `com0` selection and rollback to `pc0` passed. Checks covered per-generation boot entries, services and persistence. |
| [Disk expansion](vm.md#disk-expansion) | A 24 GiB root grew offline on a 40 GiB raw disk using native OpenBSD tools on 2026-11-02. GPT/disklabel checks, UEFI boot, DUID root/EFI mounts, data and loader checksums, allocation beyond the original capacity, generation rollback, full store verification and a fresh regular-user build passed. The final offline filesystem check was clean. |
| Sandbox snapshot copying | Nine focused source-method probes passed on Linux and OpenBSD on 2026-10-29. Source-path races and set-ID handling reproduced before the fixes. Rebuilt Nix passed host-mapping and store-isolation checks. |
| Sandbox helper policies | All 55 focused native probes passed on 2026-10-29. Launcher pledge, supervised error draining, unveil and IPC cleanup passed. Native descriptor cleanup closes files, directories and sockets above lowered limits, including across chroot and exec; six failures reproduced with the old cleanup function. Cleanup completion also waits for successful file-flag cleanup. Rebuilt Nix passed runtime, PTY and daemon checks. |
| Failed-build cleanup | Before the fix, a build directory under `/tmp` allowed a symlink replacement to make `--keep-failed` change a host fixture from `0600` to `0755`. All 14 focused native cleanup probes passed on 2026-10-29. Eight replacements failed before the identity check; two further probes reproduced filesystem cleanup proceeding before process cleanup succeeded in builds without a private routing domain. Rebuilt Nix passed replacement and retention checks. |
| Build file flags and recovery | All 30 focused native probes passed on 2026-10-30, including protection of host fixtures and shared input inodes. Rebuilt Nix passed flagged-output and failed-build checks, plus ordinary and strict fixed-output retries after worker death, daemon restart and reboot. Recovery covers the same or a different UID, busy-owner refusal, detached processes and IPC cleanup. |
| Process-kill helper | Ten focused native probes passed on 2026-10-29. The helper closes extra descriptors and pledges `stdio proc` after switching UID; it kills detached/stopped build processes while protecting other UIDs and leaving the parent unrestricted. Four cases failed with the previous function. Rebuilt Nix passed cancellation, worker-death recovery and cleanup checks. |
| [Sandbox package builds](testing.md#development-runs) | Fresh Hello, fmt, inih, MarkupSafe, shfmt and dbmate builds passed with self-hosted rebuilt Nix on 2026-10-31, preserving recipe checks. Parallel isolation, store verification, regular-user consumers and cleanup passed, including C/C++ linkage, the Python C extension and SQLite cgo migrations. |
| [Build-tool workflows](testing.md#development-runs) | Five fresh stdenv/Make, Autotools/Libtool, CMake/CTest, Meson and Python wheel/C-extension projects passed on 2026-10-31 with self-hosted rebuilt Nix. Includes seven API groups covering process pools, threads, locks/mmap, Unix sockets/descriptor passing, private IP loopback and SQLite WAL. All eleven packages and workflow projects passed together with self-hosted Nix, including parallel isolation, store verification, regular-user consumers and process/domain cleanup. |
| Shared LLVM 22 | An r4 VM booted the kernel built with Zig’s all-target toolchain and rolled back to the original kernel. The combined compressed release inputs grew by 43.44 MiB, including toolchains. |
| LLVM X86 `check-all` | LLVM 21.1.8 passed 34,422 tests and LLVM 22.1.8 passed 36,277, with no unexpected failures in either run. |
| Clang and LLD | Full suites disabled; focused compile/link and OpenBSD library-search checks pass. Userland uses LLVM 21.1.8; the kernel uses 22.1.8. |
| libffi | 1,750 passed. |
| fmt, CFFI, libevent | 21 fmt groups and ten selected CFFI `extern "Python"` tests pass. Libevent uses [test adjustments](../tests/packages/libevent.nix). |
| sqlite-utils | 1,458 passed, 16 skipped. Two Hypothesis modules excluded because native Rust is unavailable. |
| Go 1.27.4 | In short mode, 261 standard-library packages and 117 command packages passed on r4. Another 121 and 114 respectively had no tests. Pure Go, SQLite cgo, regular-user builds and shfmt passed. |
| Ruby 3.4.13 | 2,022 bootstrap tests passed on r4. |
| PHP 8.5.13 | Across `basic`, `classes` and `lang`, 686 tests passed and 27 were skipped on r4. |
| libc++abi | 58 passed, 22 unsupported. |
| libc++ | 9,948 passed, 782 unsupported, 49 expected failures. Includes all 393 header-visibility tests. Floating-point atomic stress runs serially to fit OpenBSD's thread table. |

## Limitations

| Area | Remaining limits |
| --- | --- |
| Isolation | Sandboxing is opt-in and disabled by default. Process/IPC namespaces and TCP state remain shared; see [platform limits](build-isolation.md#limits). |
| Hosts | ARM Linux and Apple Silicon launcher runtime checks are pending. |
| Nix | Full upstream suites have not run. BLAKE3 uses its non-TBB implementation. The earlier crash after ENOSPC did not recur on stock OpenBSD 8.0 with Nix 2.36.0 or 2.36.1. Both verified the import after space was freed. The [daemon trial](installation.md#experimental-daemon-trial) used a separate multi-user setup. |
| Installation | Stock-host declarative services and conversion to a Nix-managed base are not implemented. See [installation](installation.md). |
| Base updates | The [release registries](../pkgs/openbsd/errata) cover selected errata. A full native `-current` generation and rollback are pending. |
| Toolchains | Go race detection and the full-length standard-library and command tests have not run. Compiler-rt coverage is limited to builtins, excluding sanitizers. |
| libc++ | OpenBSD has C-locale formatting and UTF-8 conversion; regional locale and missing `quick_exit` tests are unsupported. |
| Networking | DHCP renewals record DNS changes but refresh proposals on reacquisition. SLAAC ignores advertised search domains. See [networking](networking.md). |
| Routing/VPNs | Two-router tests cover BGP and PSK IKEv2 traffic. Live switches cover OSPF, RIP and IKEv1 service changes. Protocol interoperability for those three, certificates and timed rekeying remain untested. |
| DNS/NTP | Local fixtures do not validate DNSSEC or clock accuracy. |
| Mail | Local Unix-socket delivery only; custom TCP listeners, relaying, TLS and filters are unvalidated. |
| PostgreSQL 18.7 | On r4, all 762 checks passed with serial test groups and OSSP UUIDs. A local cluster generated version 1 and 4 UUIDs and ran a query with LLVM JIT. A managed cluster retained data through a live configuration change, reboot, rollback and another reboot. |
| Redis | On r4, Redis 8.12.1 and 8.12.2 used libc and preserved data across a restart over a local socket. With 8.12.1, a live switch changed the timeout from 90 to 60 seconds. Rollback restored 90 seconds, and the latest value survived reboot. |
| Inherited services | On r4, D-Bus passed six package tests with kqueue enabled. The system bus answered messages after activation and reboot with the same machine ID. Rollback stopped the daemon and removed its socket and PID file. The fcron build is blocked by `SO_PASSCRED`. |
| Maintenance | No root-device backups, accounting or optional rdist validation. Mtree does not verify the store. |
| Other packages | Bootstrap Perl disables crypt to break its libxcrypt cycle. Texinfo uses its Perl parser. Nixpkgs disables full coreutils checks on BSD; GNU make skips one `/bin/echo` test. AgentX exchanges are untested. |

Package coverage remains experimental. [Upstream work](upstream.md) tracks local
fixes; [the roadmap](roadmap.md) lists remaining integration work.
