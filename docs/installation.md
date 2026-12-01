# Install on OpenBSD

Use [single-user Nix](#install-nix-alongside-the-stock-system) for packages
on stock OpenBSD. For a Nix-managed base, [install a managed system](#install-a-managed-system)
with optional root encryption.

## Install Nix alongside the stock system

The bootstrap targets OpenBSD 8.0/amd64. It packages the project's native Nix
closure with Nix's own single-user installer, using OpenBSD's `cp` flags and
a gzip archive that the base system can extract. The tested archive is 47 MiB.
It does not install a daemon, build users, a kernel, boot files or system
activation scripts.

Download the prebuilt installer for OpenBSD 8.0/amd64 from the installer pin
on [Cachix](https://app.cachix.org/cache/nix-openbsd#pins).
To build your own copy on a [supported image host](vm.md#hosts), use:

```sh
nix build .#native-nix-binary-tarball -o result-installer
```

If you built the archive, copy
`result-installer/nix-2.35.2-x86_64-openbsd.tar.gz` to the OpenBSD host.
For the published Nix 2.35.2 archive, check its SHA-256 before extracting:

```sh
sha256 -q nix-2.35.2-x86_64-openbsd.tar.gz
```

```text
751e6441b2297e9ca887cb98fcbe28e1b8cacf03cbabab12378cf014aea0a2a8
```

As the regular user who will own the store:

```sh
uname -sr
uname -m
df -h /
tar -xzf nix-2.35.2-x86_64-openbsd.tar.gz
```

As root, create an empty `/nix` owned by that user, replacing `alice`:

```sh
install -d -m 0755 -o alice -g "$(id -gn alice)" /nix
```

Do not change ownership of an existing Nix installation. Prepare storage before
installing: stock installations often have a small root filesystem. Even
evaluating the native package set fetches sources and compiler inputs, so the
bootstrap archive's size is not a useful storage estimate. Use several GiB for
initial package use and more for builds and retained outputs. Prefer a separate
`/nix` filesystem when root is small; it must permit executing programs. The
installer does not partition disks or change mounts.

Back as the regular user:

```sh
sh nix-2.35.2-x86_64-openbsd/install --no-daemon \
  --no-channel-add --no-modify-profile
. "$HOME/.nix-profile/etc/profile.d/nix.sh"
nix --version
```

The installer rejects other releases, root execution, `--daemon` and an already
initialized store. It skips the generic Nixpkgs channel because this project
supplies the native package set. Add the following to `~/.config/nix/nix.conf`,
creating its parent directory if needed:

```ini
experimental-features = nix-command flakes
sandbox = false
build-users-group =
extra-substituters = https://nix-openbsd.cachix.org
extra-trusted-public-keys = nix-openbsd.cachix.org-1:IbN25q8l3NyIq8L16AWaJ1MNTxZRiYdzO5eYFQv1J+4=
```

Then use the native packages:

```sh
nix run github:iamanaws/nix-openbsd#hello
```

Source `nix.sh` in future shells, or add the source command to your login
profile. Single-user installation runs builds as the store owner, without the
root-operated [sandbox](build-isolation.md). Use a separate test host when
evaluating untrusted build recipes.

To remove this bootstrap, first stop its builds, remove the Nix source command
from your login profile if added, and remove the user profiles/configuration
and `/nix` after checking for data you want to retain. It creates no system
daemon or boot selection to undo.

## Keep the stock base

The stock system continues to own `/bsd`, the base directories, bootloader and
native service startup. Apply base errata with
[`syspatch`](https://man.openbsd.org/OpenBSD-8.0/syspatch.8), and follow the
release's [upgrade guide](https://www.openbsd.org/faq/upgrade80.html) and
[`sysupgrade`](https://man.openbsd.org/OpenBSD-8.0/sysupgrade.8) for release
upgrades. Handle configuration merges and `pkg_add -u` as directed by OpenBSD.
Nix updates its own packages and profiles separately.

The bootstrap passed package/cache commands, an unprivileged build and store
verification on a stock 8.0 VM with a separate `/nix`. All five available
official syspatches installed successfully; Nix and its packages still worked
after reboot. This covers errata within 8.0, not an upgrade between releases.

`syspatch` does not update copies of OpenBSD libraries inside `/nix/store`.
Those need rebuilt Nix packages too. After a stock release upgrade, use a
package set validated for that kernel; old Nix packages are not guaranteed to
work across OpenBSD releases.

Declarative services on a stock host need a separate activation target that
owns only the selected service files. It should use standard `rc.d` and
`rcctl`, retain the stock boot process, detect conflicts with existing services
and record enough state to remove its changes. The current full-system module
activation is not suitable for this path.

## Convert an existing installation

[Single-user Nix](#install-nix-alongside-the-stock-system) runs alongside stock
OpenBSD. Converting the base system in place is [planned](roadmap.md#existing-installations).

## Install a managed system

Build an amd64 UEFI installer USB from your host configuration. It carries the
complete system and works offline on the target. The installation erases the
selected disk.

For an encrypted root, configure two [disk IDs](configuration.md#build-images):
one for the softraid root (`.a`) and one for EFI on the physical disk (`.i`).
For a plain root, use the same ID for both. The default plain layout uses
`/dev/sd0a` and `/dev/sd0i`.

To set a user's login password during installation, declare a password file
for that user in the host configuration before building the image. For example:

```nix
{
  users.users.alice.hashedPasswordFile = "/var/db/alice.hash";
}
```

From your flake directory, build the installer:

```sh
nix run --inputs-from . nix-openbsd#build-image -- --flake .#my-openbsd
```

If native packages need building and you have no OpenBSD builder, run the
same command with a [temporary builder](vm.md#temporary-builder):

```sh
nix run --inputs-from . nix-openbsd#with-builder -- \
  nix run --inputs-from . nix-openbsd#build-image -- --flake .#my-openbsd
```

For a plain Nix module, run this from the directory containing `configuration.nix`:

```sh
nix-shell ~/src/nix-openbsd/installer/shell.nix --run \
  'with-builder nix-build ~/src/nix-openbsd/installer --argstr configuration "$PWD/configuration.nix"'
```

For a keyboard and display, set `boot.loader.stand-openbsd.console` to `"pc0"`
in the host configuration. Write `result/install.img` to the whole USB device
and boot it. Choose **(S)hell** and identify the USB with `sysctl hw.disknames` (disk ID
`6e69786f62736469`). For a USB at `sd1`:

```sh
cd /dev && sh MAKEDEV sd1
mount -r /dev/sd1a /mnt
sh /mnt/install
```

Choose the target disk and confirm its name. For an encrypted root, enter
the passphrase when prompted.

If you configured a password file, run these commands after `sh /mnt/install`
finishes. Enter the user's login password at the prompt.

```sh
cd /mnt2/var/db
umask 077
encrypt -b a -p > alice.hash.new && mv alice.hash.new alice.hash
```

The system reads the hash on first boot and at each activation. To manage the
password with `passwd` later, remove `hashedPasswordFile` from the configuration.

Run `halt -p`, remove the USB and boot the installed disk.

### Using stock OpenBSD media

Boot the official OpenBSD 8.0 installer (`install80.img` or `cd80.iso`) and
choose **(S)hell**. On an existing OpenBSD 8.0 system, you can also start the
installer by typing `bsd.rd` at the `boot>` prompt.

You can also install from a running OpenBSD system onto a spare disk. Check
its model and size with `dmesg` and `disklabel`. The example uses `sd0`.

```sh
cd /dev
sh MAKEDEV sd0
fdisk -gy -b 532480 sd0
```

For a **plain root**, create and mount `sd0a`.

```sh
echo '/ *' | disklabel -w -A -T- sd0
newfs /dev/rsd0a
mount /dev/sd0a /mnt
```

For an **encrypted root**, use this block instead. Enter a passphrase at the
`bioctl` prompt. Use the device it reports in place of `sd1`.

```sh
echo 'RAID *' | disklabel -w -A -T- sd0
bioctl -c C -l /dev/sd0a softraid0
sh MAKEDEV sd1
dd if=/dev/zero of=/dev/rsd1c bs=1m count=1
fdisk -iy sd1
echo '/ *' | disklabel -w -A -T- sd1
newfs /dev/rsd1a
mount /dev/sd1a /mnt
disklabel sd1
```

For either layout, format the EFI partition and read the physical disk's DUID.

```sh
newfs_msdos /dev/rsd0i
disklabel sd0
```

In the [host configuration](configuration.md#build-images), set the EFI device
to the `sd0` DUID followed by `.i`. For root, use the DUID of the disk
mounted at `/mnt` followed by `.a`. Use `pc0` for a keyboard and display.

On the build host, run this in the target machine's configuration directory.
It produces `system.tgz`, an archive of its kernel, packages, configuration
and boot files. Copy the archive to media separate from the target disk.

```sh
nix build .#native-install-set -o result-install
sha256sum result-install/system.tgz
```

In the installer shell, check the digest against the build host's, then
extract the set. The example reads the set from media mounted at `/media`.

```sh
sha256 -q /media/system.tgz
cd /mnt
tar -xzpf /media/system.tgz
cd dev
cp /dev/MAKEDEV .
sh MAKEDEV all
cd /mnt
umask 077
dd if=/dev/random of=etc/random.seed count=1
dd if=/dev/random of=var/db/host.random bs=64k count=1
umask 022
```

Run `installboot -cr /mnt sd0` for plain root or `installboot -cr /mnt sd1`
for the encrypted volume. If you configured a password file, follow the
password step above in `/mnt/var/db`. Then run `reboot`.

## Maintain a Nix-managed base

The project currently pins OpenBSD release sources. It does not yet track and
apply every upstream erratum. A release tag records a tested package set; it
does not imply that later errata have been incorporated. Check the current
[OpenBSD errata](https://www.openbsd.org/errata80.html).

Maintenance needs verified source errata added to the pinned recipes, rebuilds
of the affected packages and kernel, closure testing, and a new system
generation. Kernel updates require reboot. Stock `syspatch` cannot patch these
store outputs and is designed for official OpenBSD releases.

Major upgrades need a separately validated transition for the kernel,
userland, package set, configuration and persistent data. Stock `sysupgrade`
replaces conventional base files and uses `/bsd.upgrade`; it is not integrated
with the project's generation bootloader. OpenBSD also
[does not support release upgrades by rebuilding source alone](https://www.openbsd.org/faq/faq5.html).
The managed upgrade design must account for that installation transition;
changing the source version is insufficient.

Full-system release upgrades remain unimplemented. Generation rollback
restores code and configuration, not filesystem formats or application data
migrations.
