# Upstream work

Send source fixes to the project that owns the code and packaging fixes to
Nixpkgs. Keep backports until the pinned source includes the fix and the
[native checks](../tests/native/README.md) pass without the patch.
Patch names are relative to [pkgs/openbsd](../pkgs/openbsd) unless linked.

## Native OpenBSD bootstrap

Nixpkgs can cross-compile for OpenBSD, but native amd64 builds still use
host tools. Move the [bootstrap](bootstrap.md) upstream in independently
testable steps.

1. **Separate build and host Python.** Build LLVM, Clang and `clang-tools`
   with Linux Python. Omit installed Python tools when OpenBSD lacks Python,
   then drop `withoutHostPython` from the [seed](../pkgs/openbsd/native-bootstrap.nix).
2. **Check cross builds.** Test the [libc header guard](https://github.com/NixOS/nixpkgs/pull/604944),
   [shared library links](https://github.com/NixOS/nixpkgs/pull/604946) and
   [libxml2 iconv dependency](https://github.com/NixOS/nixpkgs/pull/605089)
   by building and linking their consumers.
3. **Expose the seed** in `pkgs/stdenv/openbsd` and add a Linux-to-OpenBSD job to
   `pkgs/top-level/release-cross.nix`. Use [direct dependencies](https://github.com/NixOS/nixpkgs/pull/475998#issuecomment-3953006980)
   so Nix can fetch or build each output separately.
4. **Port the [seed test](../tests/native/seed.nix).** Fetch Hello on Linux.
   As a regular OpenBSD user, build and run a C program, a C++ exception
   test and Hello. Keep host tools off `PATH` and unset `LD_LIBRARY_PATH`.
   Test native curl separately.
5. **Rebuild the [native stages](bootstrap.md#build-stages)** in order.
   Keep the [compiler and closure checks](bootstrap.md#checking-the-bootstrap)
   and exclude the entire seed from the final `stdenv` closure.
6. **Select the native stdenv** in `pkgs/stdenv/default.nix`. On OpenBSD,
   point `nixpkgs` at the upstream revision and run `nix build nixpkgs#hello`
   and `./result/bin/hello` without overlays.
   Test a cached seed and a cache miss with a Linux builder. Retire the
   local stages once the pinned replacement passes the native and VM suites.

Audit build inputs, runtime references and fixed-output fetchers separately.
Linux's build chain reaches `hex0-seed`, but rebuilding the OpenBSD CVS
fetcher can pull in a prebuilt Rust compiler through Git.

## NixBSD

The [NixBSD review notes](../upstream/nixbsd/README.md) cover the version,
`dev.db` and service startup patches, their regression tests and candidates
for later work. Check FreeBSD base, extra, netboot and a jail at each step.
Boot FreeBSD and run the [OpenBSD VM checks](../tests/nixbsd/README.md)
before removing the corresponding local adapters.

| Area | Next step |
| --- | --- |
| [Shared options](https://github.com/nix-community/nixbsd/pull/64) | Resolve the portal module's reference to `programs.fuse.enable` without importing the NixOS FUSE module. [Nixpkgs #573649](https://github.com/NixOS/nixpkgs/pull/573649) covers FreeBSD packaging. |
| [Startup](../modules/system/openbsd.nix) | Omit FreeBSD's `sysctl -i` flag on OpenBSD. Follow `netstart`'s bounded wait for IPv6 duplicate address detection before starting services. BGP failed to bind without it. |
| [Service hooks](../modules/services) | Keep BGP, IKE and PF validation in `rc_configtest` so invalid restarts preserve running daemons. Test PF reloads through `pfctl` and routing recovery over IPv4 and IPv6. |
| [Release upgrades](../overlays/nixbsd.nix) | Keep the 7.9 boot phases for [upgrade and rollback tests](testing.md#managed-release-upgrades). The 8.0 patch fails against 7.9's `rc`. |

### OpenBSD cross builds

Review the [fork's package overrides](https://github.com/iamanaws/nixbsd/blob/00e478815782cb9ce0ad32f3a36dae68cfb322b6/overlays/openbsd.nix)
for Nixpkgs. Build a consumer before dropping a linker workaround. Several
libraries built successfully even when consumers could not link them.

| Packages | What to check |
| --- | --- |
| bzip2, expat, libiconv, oniguruma, xz | Consumers need unversioned `.so` names. |
| libedit | OpenSSH's `el_init` probe needs `libedit.so`. Verify that `sftp` links to `libedit.so.0.77`. |
| gettext, Boehm GC, libxslt, Tcl | These packages link their own libraries during build or install. Check `-lintl`, `-lgc`, `-lxslt` and `-ltcl86`. |
| libarchive, libxml2 | Supply libiconv explicitly. Check character conversion in a consumer linked through `libarchive.so`. |
| curl | With [shared libidn2](https://github.com/NixOS/nixpkgs/pull/605365), check `curl --version` for `IDN` and `PSL`. libpsl needs `libunistring.so`. |
| MIT Kerberos | Drop the [backport](../pkgs/openbsd/krb5-openbsd-shared.patch) once the [compiler driver fix](https://github.com/NixOS/nixpkgs/pull/605356) resolves `__guard_local`. |
| ngtcp2 | Verify that [library-only builds](https://github.com/NixOS/nixpkgs/pull/605345) provide both libraries. The examples need `IP_PKTINFO`. |
| gawk, cmocka | Expose `u_int` with `_BSD_SOURCE` for gawk and cmocka's uptime example. |
| libxcrypt | Check explicit libc linkage. |
| Perl | Correct the false `clock_nanosleep` detection that breaks `Time::HiRes` on 8.0. |
| Git | Restore Rust in cross-built `gitMinimal` when Rust's standard library links with `libc++abi` and `compiler_rt`. |

## Nix and Nixpkgs

- Review the [Nix port](../pkgs/openbsd/nix/port) separately from the
  [experimental sandbox](build-isolation.md). Check the [locked `ptsname`
  fallback](../pkgs/openbsd/nix/port/nix-openbsd-ptsname.patch) with the
  [PTY probe](../tests/native/README.md#focused-runtime-probes).
  Use [`RLIMIT_DATA`](../pkgs/openbsd/nix/port/nix-openbsd-memory-limit.patch)
  for anonymous mappings on OpenBSD. Recheck the
  [fork workaround](nix-internals.md#openbsd-port) on each OpenBSD update.
- Cross-built Nix 2.35.6 with mimalloc 3.5.3 printed its version and aborted
  on exit. Before restoring mimalloc, run `nix --version` five times and
  check each exit status. Repeat local evaluation and an unprivileged daemon build.
- Verify the [native stdenv](../pkgs/openbsd/native-stdenv.nix) closure
  excludes bootstrap tools after changing compiler wrappers or the
  [Libtool hook](../pkgs/openbsd/fix-libtool.sh).

## OpenBSD and base libraries

| Patch or component | Next step |
| --- | --- |
| `libc-no-tags.patch` | Replace the local 8.0 refresh with Nixpkgs' patch when it applies cleanly. |
| `fdisk-readonly.patch` | Propose loading the boot-code template only for write and interactive operations. The native security report exercises read-only access. |
| [whereis](../pkgs/openbsd/whereis-path.patch) | Keep profile lookup local. Stock OpenBSD searches standard directories, while Nix profiles expose programs through `PATH`. |
| `librthread-private-semaphores.patch` | Propose separating private futex wakeups after fork. Preserve shared and named semaphore behavior. |
| DHCP renewal | Ask OpenBSD about publishing updated DNS servers on renewal. `dhcpleased` records the new servers but only publishes a resolver proposal on acquisition or reacquisition. |
| `mandoc-pledge.patch` | Compare OpenBSD's source and errata before proposing the `tmppath` replacement to mandoc. |
| [GMP amd64](../pkgs/openbsd/gmp) | The seven [ports patches](https://github.com/openbsd/ports/tree/a0405f41a19c7b630930de0591709614ffcc375f/devel/gmp) passed 199 tests with one skip on Intel with indirect branch tracking (IBT). Repeat fat dispatch and arithmetic checks on a different CPU family before changing the generic bootstrap default. |
| `libffi-openbsd-closures.patch` | Keep the [ports adaptation](https://raw.githubusercontent.com/openbsd/ports/master/devel/libffi/patches/patch-src_closures_c) until closure tests pass without writable executable mappings. |

### Pipe close notifications

On OpenBSD, a writer waiting on a full pipe can miss `EV_EOF` when the
reader closes, even though the next write returns `EPIPE`. The
[kernel patch](../pkgs/openbsd/sys-pipe-eof.patch) sets `PIPE_EOF` in
[`pipe_destroy`](https://github.com/openbsd/src/blob/716937e8f16df5bc55f2f06238bdc824f13d0829/sys/kern/sys_pipe.c#L777-L810)
before waking the [write filter](https://github.com/openbsd/src/blob/716937e8f16df5bc55f2f06238bdc824f13d0829/sys/kern/sys_pipe.c#L917-L936).

Submit the patch with the [probe](../tests/upstream/openbsd-pipe.c).
Run it on the booted kernel to check empty and full pipes. The
[VM suite](../tests/vm/client.sh) covers the full pipe with a waiting writer.

```sh
cc tests/upstream/openbsd-pipe.c -o pipe-test && ./pipe-test
```

## LLVM

Check the [native toolchain](../pkgs/openbsd/native-toolchain.nix) patches
against both the userland and kernel compilers.

### Runtime libraries

| Patch | Next step |
| --- | --- |
| `libcxxabi-openbsd-futex.patch` | Submit the OpenBSD futex constants (1/2 instead of 0/1). The guard probe fails before the patch and passes after it. The default mutex implementation masks the bug. |
| `libcxx-openbsd-mbstate.patch` | The [C++03 follow-up](../upstream/llvm/libcxx-mbstate-cxx03.patch) fixes a repeated directory in the module map in [#200940](https://github.com/llvm/llvm-project/pull/200940). Run the [module probe](../tests/upstream/llvm-mbstate.py) and full suites before replacing the local patch. |
| `libcxx-openbsd-locale-headers.patch` | Minimize the declarations needed with `_XOPEN_SOURCE=500`. [#228306](https://github.com/llvm/llvm-project/pull/228306) addresses locale encoding separately. |
| [libc++ test features](../tests/native/libcxx-openbsd-test-features.patch) | Split locale, `quick_exit` and thread limits into separate changes. Keep C and UTF-8 coverage and require `quick_exit` where promised. |
| [libc++ socket removal](../pkgs/openbsd/libcxx-openbsd-remove-all.patch) | On OpenBSD, `openat(O_DIRECTORY)` returns `EOPNOTSUPP` for Unix sockets. Submit the `remove_all` fix with its regression test. Keep lookup and unlink relative to the parent descriptor and never follow symlinks. |
| [libunwind tests](../pkgs/openbsd/native-cxx-runtimes.nix), `libunwind-resume-test.patch` | Upstream the IBT landing pads in the assembly test separately from the `unw_resume` test's indirect return. |

#### OpenBSD/amd64 signal frames

`_Unwind_Backtrace` stops at the signal trampoline because it lacks unwind
metadata. Support unwinding past it while preserving execute-only mappings
and IBT.

`check-unwind` still runs `signal_unwind.pass.cpp` and
`unwind_leaffunction.pass.cpp`. Remove each [expected failure](../pkgs/openbsd/libunwind-openbsd-signal-tests.patch)
when the corresponding signal or leaf-function trap test passes on OpenBSD/amd64.

### Linux host tools

- **`llvm-config-native`** loads OpenBSD's zlib on Linux and exits 127.
  The guest seed excludes this helper.
  [Nixpkgs #324986](https://github.com/NixOS/nixpkgs/pull/324986) covers
  targets the build machine can run. For OpenBSD, point `ZLIB_ROOT` and
  `ZLIB_INCLUDE_DIR` in the [native CMake flags](https://github.com/NixOS/nixpkgs/blob/620217a17b60f1467720fea38a0acb7573cf30e7/pkgs/development/compilers/llvm/common/llvm/default.nix#L545-L562)
  at Linux zlib. Run `env -i "$dev/bin/llvm-config-native" --version` and
  verify that target LLVM still links to OpenBSD zlib.
- **`dsymutil`** passed the [recursive DWARF test](https://github.com/llvm/llvm-project/blob/llvmorg-23.1.7/llvm/test/tools/dsymutil/X86/DWARFLinkerParallel/odr-recursive-dependence.test)
  with one thread but crashed once in `SyntheticTypeNameBuilder::addDIETypeName`
  with the default thread count. Retest on LLVM main before reporting it.
  [LLVM #209553](https://github.com/llvm/llvm-project/pull/209553) covers
  type name stability. OpenBSD passed after increasing worker stack sizes.

### Driver and linker

- Retire `clang-openbsd-static-pie.patch` and `clang-openbsd-no-pie.patch`
  once Clang includes [118efe76](https://github.com/llvm/llvm-project/commit/118efe7680bdc010ab984f8ae4505699f53bbca6)
  and [a2171756](https://github.com/llvm/llvm-project/commit/a2171756dd5d690faf30bafe63810d1dc6cdb342)
  and passes the driver and linking checks.
- Review `lld-openbsd-library-search.patch` with `clang-openbsd-lld-emulation.patch`.
  Clang and Zig select `_obsd` so LLD prefers `libfoo.so.major.minor` over
  the archive. Preserve GNU ld arguments and bootstrap symlinks for older
  linkers. The [lookup tests](../tests/upstream/lld-openbsd.py) cover version
  ordering, search paths, static links and sysroots.

### LLVM libraries and tests

| Patch | Next step |
| --- | --- |
| [Timed waits](../pkgs/openbsd/llvm-openbsd-wait-timeout.patch) | Submit child-specific reaping first. Review timeouts separately. Process-wide alarms conflict with concurrent waits, and 10 ms polling adds overhead. See [#19243](https://github.com/llvm/llvm-project/issues/19243). |
| `llvm-interpreter-roundeven.patch` | Propose interpreter lowering without libm `roundeven`. The [probe](../tests/native/llvm-roundeven.cc) passes all four rounding modes. [#188898](https://github.com/llvm/llvm-project/pull/188898) covers library availability. |
| `llvm-openbsd-orc-ibt.patch` | Propose IBT landing pads for ORC stubs and trampolines. OpenBSD redirection and lazy-call tests pass. See the [Linux report](https://github.com/llvm/llvm-project/issues/44358#issuecomment-981024821). |
| `llvm-orc-example-jit-model.patch` | Select the [IBT-enabled JIT model](https://github.com/llvm/llvm-project/commit/01a32f2bd3fad4331cebe9f4faa270d7c082d281) in the [object-file example](https://github.com/llvm/llvm-project/blob/39b92a463a62c9bd6c9bf1cca0b49cebdfd5a715/llvm/examples/OrcV2Examples/OrcV2CBindingsAddObjectFile/OrcV2CBindingsAddObjectFile.c#L103-L105). |
| `llvm-openbsd-cas-sync.patch` | [Sync the mapping](https://github.com/llvm/llvm-project/pull/153632) before releasing the [CAS lock](https://github.com/llvm/llvm-project/blob/39b92a463a62c9bd6c9bf1cca0b49cebdfd5a715/llvm/lib/CAS/MappedFileRegionArena.cpp#L284-L292). Reproduce on LLVM main and include the revision and minimal `mmap`/`pread` probe. |
| [lit resource limits](../pkgs/openbsd/llvm-lit-resource-limits.patch) | Propose splitting `ulimit -v` from the [other limit tests](https://github.com/llvm/llvm-project/pull/173155). OpenBSD lacks `RLIMIT_AS` but supports stack, file size and descriptor limits. |

## Language toolchains

### GHC and Cabal

| Upstream | Change and regression check |
| --- | --- |
| [GHC](../pkgs/openbsd/ghc-openbsd-ibt.patch) | Add IBT landing pads on OpenBSD amd64. Haddock generated the library index, and both static and dynamic builds passed the C callback and jump table tests. |
| [Nixpkgs](../pkgs/openbsd/native-system-packages.nix) | Use the unwrapped linker only for GHC's `ld -r` object merges. The wrapper adds `-liconv`, but OpenBSD's libiconv package only provides a shared library. |
| [Cabal](../tests/packages/haskell.nix) | Enable OpenBSD RPATH support. Without it, `vector` retained a temporary build path and a Cabal-installed executable failed after moving the build directory. |
| [Haskell network](https://github.com/haskell/network/blob/master/tests/Network/Socket/ByteStringSpec.hs) | Expect `MSG_DONTWAIT` from `recvMsg` on nonblocking OpenBSD UDP sockets. |

### Go and Zig

- Propose the [Go bootstrap](../pkgs/openbsd/go-bootstrap.nix) and
  [store library paths](../pkgs/openbsd/native-go.nix) to Nixpkgs. Review
  Go's direct linker flag separately. LLD expects `-no-pie` for OpenBSD.
- Propose [native libc discovery](../pkgs/openbsd/zig-native-libc.patch) to
  Zig. The compiler found Nix libc, honored an explicit loader and used
  `/usr/lib` and `/usr/libexec/ld.so` on stock OpenBSD. See the
  [Guix loader proposal](https://codeberg.org/ziglang/zig/pulls/35847).
- Submit [amd64 branch protection](../pkgs/openbsd/zig-openbsd-ibt.patch)
  separately for LLVM and Zig's x86 backend. Test indirect calls from C and
  jump tables on an IBT CPU. Missing `ENDBR64` instructions cause `ILL_BTCFI`.
- Split the [self-hosted ELF linker changes](../pkgs/openbsd/zig-openbsd-elf.patch)
  into library lookup and program headers. Search for versioned shared libc
  before falling back to `libc.a`. The kernel needs the OpenBSD note from
  `crtbegin.o` in `PT_NOTE` to run the executable and `PT_OPENBSD_RANDOMIZE`
  to initialize the stack guard.

### Node.js and libuv

| Patch | Next step |
| --- | --- |
| [execve-empty-argv](../pkgs/openbsd/nodejs/execve-empty-argv.patch) | Propose supplying an empty first argument to `process.execve()` for an empty argument list on OpenBSD. All three upstream tests pass. |
| [Ada include order](../pkgs/openbsd/nodejs/ada-include.patch) | Include Ada before the resolver headers so OpenBSD's `QUERY` macro cannot rewrite the enum. |
| [wildcard-listen](../pkgs/openbsd/nodejs/wildcard-listen.patch) | Send the smaller change to OpenBSD ports. Both cluster regressions pass when workers and the primary use the same IPv4 wildcard. |
| [wasm-stacks](../pkgs/openbsd/nodejs/wasm-stacks.patch) | Track the [ports proposal](https://www.mail-archive.com/ports%40openbsd.org/msg141772.html) and retest WebAssembly promise suspension when updating V8. |
| [test-network](../pkgs/openbsd/nodejs/test-network.patch) | Revisit the flaky classification when [Node's HTTP/2 ping test](https://github.com/nodejs/node/blob/v24.22.3/test/sequential/test-http2-ping-flood.js) changes. It passed twice and exhausted its heap twice. Nixpkgs skips tests marked flaky. |
| [libuv-ipv6-scope](../pkgs/openbsd/nodejs/libuv-ipv6-scope.patch) | Propose extracting the interface index from OpenBSD link-local addresses. Include a scoped UDP round trip. |
| [File watchers](../pkgs/openbsd/nodejs/test-watch.patch) | Separate the startup race from tests that require a filename. OpenBSD's kqueue omits filenames for directory events. See [#61520](https://github.com/nodejs/node/issues/61520). |
| [Platform tests](../pkgs/openbsd/nodejs/test-platform.patch) | Review child exit status, file permissions and loader errors separately. |
| `test-stdout-close-catch` | Keep the [shell reader](../pkgs/openbsd/nodejs/test-platform.patch) for the `EPIPE` checks until the builder boots the [patched kernel](#pipe-close-notifications). Then restore the Node.js reader. |
| [libuv-enodata](../pkgs/openbsd/nodejs/libuv-enodata.patch) | Preserve `UV_ENODATA = -4024` in C++ when headers define `ENODATA` as `9919`. Both Node errno tests pass. Include a C/C++ regression test for libuv. See [FreeBSD fix #3999](https://github.com/libuv/libuv/pull/3999). |
| `libuv-openbsd-tests.patch` | Update libuv's network error and amd64 structure size expectations. |

## Other packages

| Upstream | Patch and next step |
| --- | --- |
| [Boost.Context](../pkgs/openbsd/boost-context-ibt.patch) | Test both context switches with IBT enabled. The assembly jumps back into the wrapper, so the return address needs an indirect branch landing pad. |
| gnulib | Keep `gnulib-openbsd-fseeko.patch` until tar bundles opaque `FILE` support and passes the [compile probe](../tests/upstream/gnulib-fseeko.py) and native checks. Gzip 1.15 includes the fix. |
| gnulib | Propose `gnulib-openbsd-case-mapping.patch` for Unicode case conversion in grep and `diffutils-openbsd-pipes.patch` for distinct anonymous pipes in diffutils. |
| Nixpkgs | Review `gnumake-tests-shell.patch` against the packaged default shell selected through `PATH`. |
| doctest | Identify OpenBSD in platform tests with `doctest-openbsd.patch`. |
| toml11 | Parse hex floats with `strtof` and `strtod` in `toml11-openbsd-hexfloat.patch`. Investigate OpenBSD's `sscanf` separately. |
| psutil | Check systems without swap devices before proposing `psutil-openbsd-no-swap.patch`. |
| sqlite-utils | Retire `sqlite-utils-batch-test.patch` when the subprocess test uses a bounded wait for the batch commit. |
