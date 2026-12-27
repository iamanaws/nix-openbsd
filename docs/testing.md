# Run tests

From a checkout:

```sh
nix run .#test
```

Run one suite, select several, or include the long native toolchain checks:

```sh
nix run .#test -- --suite dns
nix run .#test -- --suite local --suite generations
nix run .#test -- --all
nix run .#test -- --list
```

Use `--package` once per check to prepare only the requested packages.
For example, to test libevent and Lua together, run

```sh
nix run .#test -- --package libevent --package lua
```

Names come from `checks.x86_64-openbsd`. Use `--suite packages` for all checks.
The `packages` check includes the interactive tmux test. The
[`interop` check](../tests/packages/interop.nix) runs Bash as a regular user,
creates a SQLite database with Python and passes it through curl and Git.
It verifies the query result and compares the files byte for byte.

Uncached builds of `nodejs`, `npm`, `pnpm` and `yarn` require the
`openbsd-wxneeded` feature. Use an [opted-in builder](vm.md#temporary-builder)
to build them. Selecting a check does not enable the exception.

VM suites run on x86_64 Linux, normally with KVM. Local checks also run on other
supported hosts. VM suites run sequentially.

[Local checks](../tests/local.nix) evaluate the test configurations together.
Nix can run and cache the runner, generation and snapshot tests independently.
[Suite definitions](../tests/suites.nix) select the runner and fixtures for each test.
[Native targets](../tests/targets.nix) group the requested fixtures into one build.
The guest checks that its output paths match the host’s plan before building
and exports only the paths the host is missing.

## Suites

| Suite | Coverage |
| --- | --- |
| `local` | Unit tests, sandbox snapshot-copy probes and configuration evaluation without a VM. These checks also run through `nix flake check`. |
| `base` | Services, HTTPS, MTU, IPv6 routes and network startup failures. |
| `packages` | C/C++, SQLite, tmux, Python/CFFI, libevent, sqlite-utils, Perl DBI with DBD::SQLite, Jinja2 with MarkupSafe, Go migrations with sql-migrate, Lua 5.4 with LuaRocks and Penlight, packaged and Bundler-built Redcarpet, PHP APCu, and Composer with Medoo and PDO SQLite. |
| `go` | Short tests for the standard library and `cmd/...`, pure Go, SQLite cgo, shfmt and regular-user builds. |
| `dhcp`, `slaac` | Boot, leases/lifetimes, DNS, static exclusions, carrier recovery and reboot. |
| `vm` | Fresh image, [pipe close notifications](upstream.md#pipe-close-notifications), package commands, cache downloads and restart. |
| `workflow` | Personal configuration, native builds, offline evaluation after GC, login defaults, live switching and rollback. |
| `generations`, `dns`, `logging`, `doas`, `mail`, `maintenance` | [Generation checks](../tests/generations/README.md), including failure recovery, rollback, GC and boot recovery. |
| `cron-fallback` | Automatic cron reload on switch and rollback without `cronctl`, then a reboot. |
| `network` | [Two-router transit, BGP, PF and IPsec](../tests/network/README.md). |
| `isolation` | [Nix sandbox](build-isolation.md): filesystem/network isolation, compiler consumers, daemon policy, helper policies, exec-policy compatibility, resource limits, shared kernel state and lifecycle cleanup. |
| `sandbox-packages` | Fresh native packages and build-tool workflow projects through a sandboxed daemon, with parallel builds and regular-user consumers. |
| `sandbox-nix` | Rebuild all 14 Nix components inside the sandbox, then run native runtime, local/daemon PTY, isolation and fresh package checks with the rebuilt Nix. |
| `native` | [Bootstrap, toolchain, C++ and Nix](../tests/native/README.md). Also selectable as `bootstrap`, `toolchain`, `cxx` or `nix`. |

`checks.x86_64-openbsd.cargo` runs Cargo tests and rustdoc offline. A local
crate calls libc's `getpid` and compares it with Rust's `std::process::id`.
The check also verifies branch protection and runs ripgrep with PCRE2.
Git builds with Rust enabled and runs its own install check.

`checks.x86_64-openbsd.haskell` uses Happy to generate a parser, then builds
and tests it offline with GHC and Cabal. C code calls back into Haskell.
The check installs the parser as a shared library and runs the linked
executable after moving the build directory and unsetting `LD_LIBRARY_PATH`.

`checks.x86_64-openbsd.ruby-bootstrap` runs Ruby's upstream bootstrap tests
with the installed interpreter. `checks.x86_64-openbsd.php-core` runs PHP's
`basic`, `classes` and `lang` test directories offline with the installed CLI.

With GHC 9.12.4 and cabal-install 3.18.1.0, use `-j` for parallel builds.
If you pass `--semaphore`, Cabal warns that the semaphore versions differ
and falls back to ordinary parallel jobs.

`checks.x86_64-openbsd.zig` runs a libc test, checks the ELF interpreter and
library search path, and verifies that the linker prefers a versioned shared
libc over a static archive. It fetches ncdu's pinned dependencies on OpenBSD
and checks the file size in an exported scan.

On amd64, both `-fllvm` and `-fno-llvm` must link against versioned libc,
preserve the OpenBSD ELF note and produce a nonzero stack guard at startup.
A separate test uses the system linker and calls Zig code through a C
function pointer. Run it on a CPU with indirect branch tracking (IBT) to
catch missing branch targets.

The Zig package runs upstream's `test/behavior.zig` with the installed
compiler. Set `NIX_VM_MEMORY=8192` when building Zig from source with
`with-builder`. The default 4 GiB guest ran out of memory compiling `zig2.c`.

To test [Zig's self-hosted linker](upstream.md#go-and-zig) from the Zig
source tree on amd64, run `zig test -fno-llvm -lc -fstrip -I test test/behavior.zig`.
Stripping debug information keeps the executable within OpenBSD's text size limit.

`checks.x86_64-openbsd.nodejs` runs the installed Node.js binary on a
[builder with `--wxneeded`](vm.md#temporary-builder). It fetches an HTTP response
over IPv4 loopback and executes a WebAssembly function.

The JavaScript package checks fetch locked dependencies on OpenBSD, verify the
cache hash and build offline on the same builder.

| Check | Fetcher and hooks | Installed package test |
| --- | --- | --- |
| `npm` | `fetchNpmDeps` v2, `npmConfigHook`, `npmBuildHook`, `npmInstallHook` | The default TypeScript compiler and TypeScript 5 each compile a consumer that Node runs against the installed tree-sitter-json native addon. |
| `pnpm` | `fetchPnpmDeps` v5, `pnpmConfigHook`, `pnpmBuildHook` | Run sql-formatter and compare the formatted SQL. |
| `yarn` (Yarn Classic) | `fetchYarnDeps`, `yarnConfigHook`, `yarnBuildHook`, `yarnInstallHook` | Run blade-formatter and compare the formatted template. |

The default run excludes `native`, `sandbox-packages` and `sandbox-nix`; `--all` adds them.
`--full` aliases `--all`. For selected generation suites, `--live-only` skips
reboot, GC and console recovery:

```sh
nix run .#test -- --suite dns --live-only
```

## Managed release upgrades

Use two managed releases with release-aware `nixos-rebuild` and the older
generation's VM launcher. On amd64 Linux with KVM, run:

```sh
python3 tests/generations/release-upgrade.py --launcher ./old-vm \
  --from-system ./old-system --to-system ./new-system
```

The VM boots without external network access and imports the new closure
from a read-only disk. It verifies rollback, Nix builds,
SSH, the Nix daemon and a file in the root home directory.

## Development runs

The runner starts with the same pinned VM as `with-builder`, builds fixtures
inside OpenBSD, transfers outputs and selects the checkout's native system.
`--baseline` chooses another published VM.

To reuse inputs, supply a stopped VM directory containing `disk.qcow2` and
`efi.fd`:

```sh
nix run .#test -- --suite dns --vm-state ./openbsd-native-vm
```

The builder uses a private copy. Network tests boot separate copies of the
prepared disk. Each generation suite starts with a fresh native VM and
imports its own fixtures to keep unrelated builds out of garbage collection.

Focused runs stop if they would rebuild LLVM or the C++ runtimes. Prepare
those with native suites or an existing VM.

Isolation checks enable the OpenBSD sandbox in a temporary daemon inside one
disposable VM. They cover regular-user builds, concurrent domains, cancellation,
timeouts, abandoned workers and cleanup, plus descriptor inheritance, IPC
permissions and domain 0 access. The native VM keeps sandboxing disabled
by default.

To build the package recipes with fresh outputs and their existing checks:

```sh
nix run .#test -- --suite sandbox-packages --vm-state ./openbsd-native-vm --keep
```

The suite preloads build inputs, adds a unique nonce, and rejects substituted
outputs. Build hooks verify the UID, routing domain, hidden host files and
blocked host listeners. Installed consumers check C/C++ linkage, the Python
C extension, shell formatting and SQLite migrations through cgo.

Five small projects add explicit workflow coverage alongside the six packages:

| Workflow | Exercised behavior |
| --- | --- |
| stdenv and Make | Shell pipes/process substitution, find/xargs, editing and patching, tar links, gzip/bzip2/xz, checksums, static archives, compiler response files and pkg-config linkage. |
| Git and Perl | Offline clone through upload-pack, archive/fsck, Perl threads and native XS modules. |
| Autotools | Autoconf/Automake/Libtool regeneration, shared-library build, `make check` and installed executable. |
| CMake | Ninja build, CTest, C++ threads, shared-library installation and runtime linking. |
| Meson | Ninja build, tests, shared-library installation and pkg-config metadata generation. |
| Python | PEP 517 wheel and C extension; fork/spawn/forkserver process pools, threads, mmap/flock, Unix sockets and descriptor passing, private IPv4/IPv6 loopback and SQLite WAL. |

The `sandbox-nix` suite runs this same coverage with the rebuilt Nix daemon.
Inside a native VM with sandboxing configured, the guest
[`sandbox-packages/proof.py`](../tests/sandbox-packages/proof.py) accepts
`--managed` to use the running system daemon.

`--workflows-only` runs the five workflow projects and their installed consumers.
It skips preparation of the six other packages, including the Go toolchain and
module downloads for shfmt and dbmate.

```sh
nix run .#test -- --suite sandbox-packages --workflows-only --vm-state ./openbsd-native-vm --keep
```

To rebuild Nix and its internal libraries under isolation while reusing the
compiler and external dependencies:

```sh
nix run .#test -- --suite sandbox-nix --vm-state ./openbsd-native-vm --keep
```

The suite rejects old component references in the rebuilt Nix closure. Runtime
checks select its CLI and daemon explicitly. Existing Nix recipe settings are
preserved; this does not run the full upstream Nix test suites.

DHCP uses a private two-guest link, short leases and a local DNS fixture.
It checks renewed leases, then DNS refresh after carrier recovery, matching
[OpenBSD 8.0 behavior](networking.md#ipv4-dhcp).
SLAAC uses two links with `rad`; pausing advertisements tests natural expiry.
Routing topology is documented with its suite. Go supplies a localhost hosts
file when absent for libc lookup tests.

| Resource | Default |
| --- | --- |
| Regular guest | 2 CPUs, 4096 MiB RAM. |
| Native bootstrap guest | 8 CPUs, 16384 MiB RAM. |
| Guest disk limits | 40 MiB/s reads, 20 MiB/s writes. |
| Host Nix build | One job, two cores. |
| Suite timeout | One hour; two hours for `isolation`; 24 hours for native bootstrap and `sandbox-nix` suites. |

`NIX_VM_CORES` and `NIX_VM_MEMORY` override guest resources.
`--timeout SECONDS` overrides the suite limit, including preparation for the first suite that needs it.

## Reports

Use an empty output directory:

```sh
nix run .#test -- --all --work-dir test-results
```

The runner writes `results.json`, `junit.xml` and per-suite logs. The `prepare`
entry times the shared native build, including package checks. If preparation
fails, dependent suites are skipped and independent suites still run.

The runner exits with 1 if any check fails. Failed disks remain for diagnosis.
`--keep` retains successful disks too.
Nix may reuse successful package and unit-test derivations from cache.

## Additional checks

For a published commit without preloading project sources or outputs:

```sh
nix run .#test-native-vm -- --public-ref github:iamanaws/nix-openbsd/REVISION
```

On an amd64 KVM host with Intel IBT, add `--host-cpu` to exercise Boost.Context
during flake downloads and rebuilds with indirect branch tracking enabled.

On x86_64 Linux, use `NIX_VM_ACCEL=tcg nix run .#test -- --suite vm` to test
emulation. Use `nix run .#test-native-vm -- --raw-image` to run the fresh-boot and
restart checks against the [raw disk export](vm.md#raw-disk-export).
Inspect cache metadata with:

```sh
python3 tests/cache/check.py path:"$PWD" --bootstrap --cross
```

[Release preparation](development.md#cache-maintenance) runs the cold rebuild
automatically. After importing the locked sources, the guest evaluates both
the published and custom systems offline before checking their build plans.
To repeat the rebuild against the public caches on amd64 Linux with KVM:

```sh
python3 tests/cache/upgrade.py github:iamanaws/nix-openbsd/openbsd-8.0 github:iamanaws/nix-openbsd/REVISION
```

Source-specific reproducers in `tests/upstream` remain manual.
[Status](status.md) records results and coverage limits.

## Installer USB

On amd64 Linux with KVM, test a serial-console installer image using the
reference root login. Supply the OVMF firmware directory and add
`--encrypted` for a softraid root.

```sh
export OVMF_FD=$(nix-build '<nixpkgs>' -A OVMF.fd --no-out-link)
nix-shell -p qemu 'python3.withPackages (p: [ p.pexpect ])' --run \
  'python3 tests/vm/install.py --firmware "$OVMF_FD/FV" result/install.img'
```

The test installs onto a temporary disk without networking, removes the USB,
boots the installed generation and runs `nixos-rebuild dry-activate`.
