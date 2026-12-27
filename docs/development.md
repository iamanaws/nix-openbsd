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
The [overlay](../overlays/openbsd.nix) extends the Nixpkgs revision pinned
by NixBSD. See [Nix internals](nix-internals.md) for runtime fixes and
[tests](testing.md) for validation.

Check the pinned sources and [upstream work](upstream.md) before adding an
override. Record which consumer fails, the upstream fix and how to test it.
When the pin includes the fix, rerun the test without the override. For
bootstrap changes, also [check the seed and final closure](bootstrap.md#checking-the-bootstrap).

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

For native derivations that execute a `WXNEEDED` program, such as V8's
snapshot generator, add `"openbsd-wxneeded"` to `requiredSystemFeatures`.
Declare the same supported feature when registering an opted-in remote
builder. See [host configuration](configuration.md#programs-that-need-writable-executable-memory).

## Host build targets

These run on Linux:

| Target | Output |
| --- | --- |
| `native-vm` (default) | Native launcher and image, also available on [other hosts](vm.md#hosts). |
| `native-system-image` | Native QCOW2 image. |
| `native-raw-image` | Native raw `disk.img`; see [disk export](vm.md#raw-disk-export). |
| `cross-vm` | Linux cross-build of the webserver demo with native Nix. |
| `cross-vm-minimal` | Linux cross-build of the bootstrap guest, including Nix. |
| `system-image`, `toplevel` | Cross-built reference image and system closure. |
| `libagentx` | Example cross-built OpenBSD package. |

Image assembly needs the native closure locally or in the cache. EFI remains
cross-built. The [configuration template](configuration.md#build-images) also
exports images for a personal system with a configurable root size.
To run the cross-built reference demo on x86_64 Linux:

```sh
nix run .#cross-vm
```

## Cache maintenance

Prepare the current checkout on amd64 Linux with KVM. If Node.js is missing
from the cache, [build it first with an opted-in builder](vm.md#temporary-builder).

```sh
nix run .#prepare-release
```

The command builds and checks the release bundle, starting a temporary OpenBSD
builder if needed. It rebuilds a custom SSH configuration and the release system
on the previous image. The VM can reach only the signed test cache. It then
boots the release and checks SSH and the Nix daemon.
The test cache and Cachix uploads use Zstd level 12.
On success, `result-release` contains the system, builder base, installer,
packages and toolchains. `result-release/toolchains` retains GHC, Cabal,
Rust, Cargo, Zig and Node.js. `result-release/packages` retains
the [package inventory](../tools/cache-roots.nix) and the
[release tools and sources](../tools/cache-bundle.nix).

To upload a published revision and check its public availability, run

```sh
nix run .#prepare-release -- github:iamanaws/nix-openbsd/REVISION --upload
```

After verification, update all four pins from the same release bundle.

| Cachix pin | Local path |
| --- | --- |
| `openbsd-<release>` | `result-release` |
| `openbsd-<release>-packages` | `result-release/packages` |
| `openbsd-<release>-toolchains` | `result-release/toolchains` |
| `installer` | `result-release/installer` |

Keep one revision per pin. Record the single-user installer digest in
[SHA256](../SHA256). Give superseded pins one day of retention.
Development builds stay unpinned.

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
