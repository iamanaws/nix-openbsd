# Nix implementation notes

The native VM and reference demo use [native Nix 2.35.2](../pkgs/openbsd/native-nix.nix).
Standalone NixBSD and the minimal bootstrap VM use cross-built Nix.

## Runtime fixes

The [runtime overrides](../pkgs/openbsd/nix-runtime-overrides.nix) and NixBSD
overlay provide:

- Libarchive links to bzip2, Expat, LZMA and libc for compressed build logs.
- A PTY slave opened before fork, with a supervisor retaining it until the
  builder exits and output drains.
- Non-root `nixbld` execution for root's builds.
- Nix's [disconnected-client logging fix](https://github.com/NixOS/nix/commit/137096350b68d39b6f66f126b1d79963a03fff4e),
  backported so a cancelled client's broken pipe cannot abort daemon cleanup.
- Preservation of libc's thread flag across fork callbacks to avoid daemon
  deadlocks. The private `__isthreaded` symbol needs review on OpenBSD updates;
  see the [OpenBSD report](https://www.mail-archive.com/misc@openbsd.org/msg183368.html).
- Terminal and Boost compatibility fixes, with AWS support disabled.

Nix 2.35 uses the libc allocator (`withMimalloc = false`) because native
mimalloc tests abort. The evaluator requests OpenBSD/amd64's maximum 32 MiB
stack; its memory resource checks `RLIMIT_DATA`, which covers anonymous
mappings, because OpenBSD has no `RLIMIT_AS`.

The daemon sets `sandbox = false` and `build-users-group = "nixbld"`.
The opt-in [sandbox backend](build-isolation.md) adds filesystem and routing
separation through Nix's Unix builder lifecycle. Process/IPC namespaces remain
shared. Daemon tests cover compiler consumers, fixed-output fetches and cleanup.

System adapters also configure loopback before services, give curl an unversioned
linker name for Git HTTPS, and root running/booted systems against GC.

## Cross-built bootstrap

The native package set records the cross-built bootstrap tools as store paths.
Nix fetches missing paths during evaluation, even for a cached package.
Passing the producing derivations instead lets Nix evaluate packages offline
from pinned sources. This changes native store paths, including LLVM's, so
the change belongs with a toolchain rebuild.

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
