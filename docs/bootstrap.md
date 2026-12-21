# Native bootstrap on amd64

The [seed](../pkgs/openbsd/native-bootstrap.nix) is a set of OpenBSD tools
and libraries cross-compiled on Linux. OpenBSD uses the seed to build its
own standard build environment, `stdenv`. Nix can then build packages on
OpenBSD without the seed.

Evaluating a package or system leaves the seed in the cache. Nix fetches
seed outputs only when a build needs them. If a required seed output is
missing from the cache and the local store, a Linux builder must produce it.

## Build stages

The [bootstrap recipe](../pkgs/openbsd/native-packages.nix) replaces the
seed tools in stages. Each stage runs on OpenBSD.

| Build environment | Compiler | What it builds |
| --- | --- | --- |
| `bootstrap` | Seed Clang | Bash, coreutils, Perl and other build tools |
| `native-tools` | Seed Clang | compiler-rt and libc |
| `native-libraries` | Seed Clang | libunwind and libc++ |
| `native-runtimes` | Seed Clang | LLVM, Clang and LLD linked against the rebuilt libraries |
| `native-compiler` | Native Clang | Bash and coreutils |
| `native-shell` | Native Clang | The remaining build tools and Perl |
| `native` | Native Clang | Packages, Nix and the system |

The runtime, compiler and shell stages reuse Autoconf, Automake and the
autoreconf hook from `native-tools`. The final package set rebuilds them
with native Clang.

The kernel and Zig share one LLVM 22 build with all default targets. This
saves a second compiler build for a combined release. A system-only build
still compiles the backends Zig needs.

Libc needs builtins from [compiler-rt](../pkgs/openbsd/native-compiler-rt.nix).
The bootstrap builds compiler-rt without libc first, then rebuilds it with
libc for thread-local storage. The intermediate
[`native-libraries` environment](../pkgs/openbsd/native-cxx-runtimes.nix)
keeps the C++ runtimes from linking against their seed copies.

Native Clang rebuilds Bash and coreutils first so scripts installed by the
remaining tools refer to the new shell and utilities. Clang and the programs
it builds already share libc and the dynamic loader. A second build of the
runtimes and LLVM toolchain with native Clang left the size of `stdenv`
nearly unchanged, so the bootstrap skips it.

## Checking the bootstrap

Run the [standalone seed test](../tests/native/README.md#standalone-seed-test)
to check the cross-built tools before building LLVM on OpenBSD.

During evaluation, the bootstrap checks which compiler and linker each
stage uses for the libraries, toolchain and final build tools.

Nix rejects the final `stdenv` if its runtime closure contains a seed output
or a dependency outside `allowedRequisites`. To inspect the closure after
building it, run

```sh
nix-store -qR "$(nix eval --raw .#legacyPackages.x86_64-openbsd.stdenv.outPath)"
```

The seed compiler builds native Clang, but native Clang can run without it.
To see both compiler paths, inspect the build inputs.

```sh
nix eval --json .#legacyPackages.x86_64-openbsd.stdenv.cc.cc \
  --apply 'clang: { native = clang.outPath; builtWith = clang.stdenv.cc.cc.outPath; }'
```
