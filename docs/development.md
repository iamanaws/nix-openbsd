# Develop packages

Inside the native VM:

```sh
git clone https://github.com/iamanaws/nix-openbsd
cd nix-openbsd
nix build .#hello
nix run .#hello
nix run .#jq -- -n '1 + 1'
```

Builds reuse cached outputs when available. `nix develop` provides the native
compiler environment; use `legacyPackages.x86_64-openbsd` for custom derivations.

For a core dump when debugging a crash, run `ulimit -Sc unlimited` in the
shell that launches the program. The default login class sets the soft limit
to zero. Configure it with `users.classes.default.settings.coredumpsize`.

[Recipes](../pkgs/openbsd) define the stdenv, toolchain and OpenBSD utilities.
The [overlay](../overlays/openbsd.nix) extends Nixpkgs. NixBSD and Nixpkgs are
pinned separately. See [Nix internals](nix-internals.md) for runtime fixes and
[tests](testing.md) for validation.

## Native targets

Build with `nix build .#TARGET` inside OpenBSD. Packages with commands also
support `nix run .#TARGET -- ARGS`.

| Target | Contents |
| --- | --- |
| `hello`, `jq`, `curl`, `git` | Basic native package examples. |
| `sqlite`, `sqlite-utils`, `tmux` | Database tools and terminal multiplexer. |
| `go`, `shfmt` | Go toolchain and a formatter built with the Nixpkgs Go recipe. |
| `slaacd`, `slaacctl` | Native IPv6 autoconfiguration and controls. |
| `libevent`, `fmt` | C event and C++ formatting libraries. |
| `python3` | Python with zlib, ctypes, SSL and SQLite. |
| `python-cffi` | Python with CFFI and setuptools for extension builds. |
| `native-nix` | Native Nix CLI and daemon. |
| `native-system` | System used by the native VM, with an SMP kernel. |

Other base tools, including DHCP, are under
`legacyPackages.x86_64-openbsd.openbsd`.

For example:

```sh
nix run .#sqlite -- :memory: 'select sqlite_version();'
nix run .#sqlite-utils -- memory 'select 1 + 1 as result'
nix run .#go -- version
nix run .#python-cffi -- -c 'from cffi import FFI; print(FFI().sizeof("void *"))'
```

CFFI extensions should use
[`extern "Python"` callbacks](https://cffi.readthedocs.io/en/stable/using.html#extern-python-new-style-callbacks).
Legacy `ffi.callback()` requires memory permissions OpenBSD rejects.

## Host build targets

These run on Linux:

| Target | Output |
| --- | --- |
| `native-vm` | Native launcher and image; experimental launchers also exist on [other hosts](vm.md#hosts). |
| `native-system-image` | Native QCOW2 image. |
| `native-raw-image` | Native raw `disk.img`; see [disk export](vm.md#raw-disk-export). |
| `vm` | Cross-built reference demo with native Nix. |
| `minimal-vm` | Bootstrap VM. |
| `system-image`, `toplevel` | Cross-built reference image and system closure. |
| `libagentx` | Example cross-built OpenBSD package. |

Image assembly needs the native closure locally or in the cache. EFI remains
cross-built. The [configuration template](configuration.md#build-images) also
exports images for a personal system with a configurable root size.
To run the cross-built reference demo:

```sh
nix build .#vm
./result/bin/run-openbsd-webserver-vm
```

## Cache maintenance

Publication is manual.

1. Build and publish `native-system`. Run the [cache checks](testing.md#additional-checks)
   against the same published revision.
2. Use [cache-bundle.nix](../tools/cache-bundle.nix) to retain packages,
   documentation, tools, bootstrap seeds and sources. Exclude VM images,
   launchers and build history.
3. Include the base system used by the release's builder VM. Verify substitution
   and boot from a fresh VM before promoting the release.
4. Name the system and package pins after the upstream OpenBSD release
   (for example, `openbsd-8.0` and `openbsd-8.0-packages`). Update those
   same pins for subsequent builds of that release. Keep one revision of each.
5. Pin the latest single-user installer and record its digest in [SHA256](SHA256).
   Keep one installer revision. Set superseded pins to one-day retention.
   Development builds stay unpinned.

Generate the package and bootstrap roots for the bundle with:

```sh
python3 tests/cache/check.py github:iamanaws/nix-openbsd/REVISION --bootstrap --cross --report cache.json
jq '[.roots[], .bootstrap[]] | unique' cache.json > roots.json
```

Include these paths alongside the other tools and sources retained by the pin.

## OpenBSD errata

From the repository root, refresh the errata registries.

```sh
nix run .#update-errata
```

With no arguments, the updater refreshes every maintained release in
`pkgs/openbsd/errata/<release>.json`. Use `--release 7.9` to refresh one.
An existing output file selects its own release. A new output file uses the
project's default release unless you pass `--release`. The updater verifies
every signed patch. Builds select `common/` and their machine's directory.

`targets` maps source directories to package names. The updater checks both
the changed files and the rebuild instructions in each signed patch. When
several packages own the changes, each gets its own files. A directory can
list several packages that compile the same sources. An unknown directory
or a program that only needs relinking leaves the erratum in `unassigned`
until its build dependencies have been checked. Refreshes preserve reviewed
package assignments. An unassigned entry may include a `comment`, which
refreshes preserve for the same signed patch.

When adding a release, add its source and installer hashes to
[releases.json](../pkgs/openbsd/releases.json), create its versioned registry
and copy the base public key from the source tree's `etc/signify` directory
to `tools/errata/`.

### Libc resolver

The resolver is compiled by `libcMinimal`. Both `libc.so` and `libc.a` in
the native compiler's libc come from an earlier bootstrap stage. Applying
the fix only to the final package set leaves that compiler using the old libc.

OpenBSD's advisory calls for relinking eleven stock programs. Eight are
packaged here: `mt`, `dump`, `ifconfig`, `ipsecctl`, `pfctl`, `ping`, `route`
and `umount`. All eight amd64 executables link dynamically to the bootstrap
libc. The system profile also includes the static executables `kdump` and
`ktrace` (`ltrace` is another name for `ktrace`). Their builds depend on
the same bootstrap libc. To check their linkage with the cross compiler:

```sh
nix build .#checks.x86_64-linux.resolver
```

The check inspects the loader and library paths of the dynamic programs and
the linker maps of the static programs. The 8.0 registry applies the fix
to `libcMinimal` in the production bootstrap. Native validation requires a
compiler rebuilt against that libc.

## OpenBSD-current

The experimental `openbsd-current` configuration builds its kernel, userland
and bootstrap from one [source revision](../pkgs/openbsd/current.json).
The installer ISO has its own signed checksum. OpenBSD publishes its build
time in `BUILDINFO`. The exact source revision used for that binary is unknown.

To use the same source pins in a host configuration:

```nix
{
  openbsd.release = "current";
}
```

Inspect the native build plan, including the Linux-built seed tools:

```sh
nix build --dry-run .#nixosConfigurations.openbsd-current.config.system.build.toplevel
```

Keep the installer ISO in the cache when advancing the pin. OpenBSD replaces
the files in the snapshots directory.
