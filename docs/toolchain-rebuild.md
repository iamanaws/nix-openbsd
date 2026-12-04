# Toolchain rebuild

Target the managed amd64 OpenBSD 8.0 system first. The December 2 review used
[Nixpkgs `478c8314`](https://github.com/NixOS/nixpkgs/tree/478c8314389ef60a6286b825d8ab363ab62f73bd),
up from `8e56e26b`. The candidate already packages OpenBSD 8.0 from the same
base source hash as this project. Candidate versions below come from the
package recipes. The rebuilt 8.0 system passed the offline upgrade and
rollback tests with Nix 2.36.0. [Native suite results](status.md#recorded-suite-results)

| Component | Current system | Proposed build |
| --- | --- | --- |
| Userland LLVM, Clang and LLD | 21.1.8 | Follow Nixpkgs' `llvmPackages`. The candidate still selects 21.1.8. |
| Kernel compiler | 22.1.8 | Use the candidate's OpenBSD kernel recipe, which selects LLVM 22 to match the compiler major in [OpenBSD 8.0 base](https://www.openbsd.org/80.html). |
| Nix | 2.35.2 | Port to 2.36.0. The candidate also offers 2.35.6 for isolating regressions with the same toolchain. |
| OpenBSD | 8.0 | Build the kernel and userland with the reviewed release errata, including libc in the bootstrap. Keep 7.9 for upgrade tests and validate the pinned `-current` snapshot separately. |

## Build order

1. **Pin Nixpkgs.** The cross and native systems, native `hello` and raw
   installer evaluate at `478c8314`. The builder VM uses its published 8.0 pin.
2. **Check the bootstrap.** The 8.0 registry assigns the resolver fix to
   `libcMinimal`. The [resolver linkage checks](development.md#libc-resolver)
   passed for both the cross and native toolchains.
   The build plan includes Linux-built LLVM 21 seed tools and native LLVM 21
   and 22 for userland and kernel builds.
3. **Build the toolchain once per required platform and version.** Produce
   the changed seed tools on Linux, then build the native stdenv, LLVM, Clang,
   LLD and C++ runtimes in a persistent amd64 OpenBSD VM. Reuse completed
   outputs between suites. Check static and dynamic PIE, library lookup,
   exceptions and resolver linkage. Check the resulting runtime closures for
   references to the old libc or bootstrap tools. [Native suites](../tests/native/README.md)
4. **Rebuild Nix with that compiler.** Nix 2.36.0 passed the sandboxed
   self-build, runtime and package suites. The HTTP flake fetch passed with
   Intel IBT enabled. [Nix tests](testing.md#development-runs)
5. **Boot, roll back and check the cache.** Both offline upgrade and rollback
   tests passed, as did the encrypted installation and cold boot. After cache
   publication, check a fresh builder for missing substitutions before moving
   the builder pin. [Upgrade tests](testing.md#managed-release-upgrades) · [Cache procedure](development.md#cache-maintenance)

## Patches to revisit

- Keep the Clang static PIE and `-no-pie` backports for LLVM 21. Revisit
  them when Nixpkgs advances its default and run the driver and native link
  checks before removal. [LLVM patch inventory](upstream.md#llvm-review)
- Boot the kernel built with Nixpkgs' compiler selection and check TMPFS.
  The boot script uses Nixpkgs' 8.0 patch and retains the SSH host-key
  migration guard. Check host-key persistence across two boots. Keep the local
  libc tags patch for now. The candidate's patch fails a hunk against 8.0
  with fuzz disabled. Check the softraid EFI loader, daemon dependencies and
  the remaining package overrides against their [existing probes](upstream.md).

## Unassigned errata

The signed archives and registry hashes matched for all 31 entries on 8.0
and all 65 on 7.9. The table covers the 8 and 25 entries respectively that
were unassigned at review time. The numbers refer to the signed advisory for
each release. [8.0 errata](https://www.openbsd.org/errata80.html) · [7.9 errata](https://www.openbsd.org/errata79.html)

| 8.0 | 7.9 | Owner and action |
| --- | --- | --- |
| 015 | 050 | **libc resolver.** Assigned on 8.0. Cross and native checks passed for both library outputs, eight dynamically linked utilities, and static `kdump` and `ktrace`. Review the separate 7.9 assignment. |
| — | 030 | **UID/GID bounds.** Split the changes across libc, libutil, smtpd and ypldap. The advisory also requires relinking init, mountd and chroot. Check which implementation each managed configuration ships and test its ID handling. Keep the 7.9 decision separate from 8.0. |
| 013 | 024, 048 | **LibreSSL.** Portable 4.4.1 includes the TLS fixes. For 7.9 also account for libcrypto, libtls and ocspcheck. Verify the libraries and tools used by services in the new closure. [4.4.1 notes](https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-4.4.1-relnotes.txt) · [4.3.3 notes](https://cdn.openbsd.org/pub/OpenBSD/LibreSSL/libressl-4.3.3-relnotes.txt) |
| 011 | 046 | **zlib.** Nixpkgs supplies zlib 1.4. Check its fixes against both signed patches and identify consumers of zlib-ng 2.3.3 separately. The kernel's copy has its own assigned erratum. [zlib changes](https://github.com/madler/zlib/releases/tag/v1.4) |
| — | 002, 015 | **smtpd.** The same package builds smtpctl. Apply the 7.9 fixes, check that the recipe supports the 7.9 source layout, then test local delivery and the control socket. |
| — | 009, 027 | **iked.** Patch the daemon sources. Check the separate ikectl derivation, which imports files from the same directory. Run the IKE service tests. |
| — | 023 | **Unbound and unwind.** Nixpkgs supplies Unbound 1.26.2. OpenBSD unwind compiles its own copy under `sbin/unwind/libunbound`. Apply that part of the signed patch to unwind and test DNS resolution. |
| 002 | 022, 037 | **NSD.** The exact 4.15.4 tarball pinned by Nixpkgs contains both releases' simdzone fixes. Its changelog covers every advisory in 7.9's 022 update. Record coverage through the NSD package and run its native checks. [NSD 4.15.4](https://github.com/NLnetLabs/nsd/releases/tag/NSD_4_15_4_REL) |
| — | 014, 019, 033 | **Expat.** The signed patches backport fixes through 2.8.5. The candidate supplies 2.10.0. Check the XML consumers for bundled or statically linked copies before closing these entries. |
| 005 | 040 | **dbupdate.** Trace the CA bundle and timezone database in the managed image. Verify local trust overrides and zone lookup across a generation change. Record which data Nix supplies and address any missing paths. |
| — | 003, 008, 021 | **vmd, npppd, ldapd.** The managed OpenBSD package scope currently has no recipe for these daemons. Record each as unshipped and revisit when adding the package. The vmd advisory covers amd64 and arm64 despite its `common/` path. |
| 007 | 042 | **X client libraries.** The candidate versions of libX11, libXi, libXpm, libXrender and libXtst match X.Org's fixed releases. Check optional consumers against those outputs. [X.Org advisories](https://www.x.org/Development/Security/) |
| 010 | 001, 020, 032, 045 | **X server.** The candidate's 21.1.25 includes the earlier server fixes. November requires 21.1.26 or a backport. 7.9 advisory 020 also covers libXfont2, and 032 asks for a keyboard driver rebuild. Track these for configurations shipping X. [X.Org advisories](https://www.x.org/Development/Security/) |
| 020 | 055 | **X font libraries.** The candidate has libXfont2 2.0.9 and libfontenc 1.1.9. Use at least 2.0.10 and 1.1.10 respectively or verify equivalent backports before shipping them. [X.Org advisories](https://www.x.org/Development/Security/) |

Land the 8.0 bootstrap and shipped-library fixes first. Track optional X
packages independently of the headless system rebuild.

Preserve reviewed decisions when running `nix run .#update-errata`. Keep
package and file ownership in the release registry. Record fixes supplied by
another package and components absent from the managed set alongside the
signed hash. Test a second refresh, multi-package patches and relink-only
consumers. New advisories stay pending until their owners are known.
