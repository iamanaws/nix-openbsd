# Install on OpenBSD

Use [single-user Nix](#install-nix-alongside-the-stock-system) for packages
on stock OpenBSD. For a Nix-managed base, [install a managed system](#install-a-managed-system)
with optional root encryption.

## Install Nix alongside the stock system

The bootstrap targets OpenBSD 8.0/amd64. It packages the project's native Nix
closure with Nix's own single-user installer, using OpenBSD's `cp` flags and
a gzip archive that the base system can extract.
It does not install a daemon, build users, a kernel, boot files or system
activation scripts.

On OpenBSD, download the amd64 installer tarball from the installer pin on
[Cachix](https://app.cachix.org/cache/nix-openbsd#pins) into an empty
directory. To verify it, compare `sha256 -q nix-*-x86_64-openbsd.tar.gz`
with the [checksum for your tarball](../SHA256).

To build your own copy on a [supported image host](vm.md#hosts), use:

```sh
nix build .#native-nix-binary-tarball -o result-installer
```

Copy the resulting tarball into an empty directory on the OpenBSD host.

As the regular user who will own the store:

```sh
uname -sr
uname -m
df -h /
tar -xzf nix-*-x86_64-openbsd.tar.gz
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

If you need Node.js on stock OpenBSD, a separate `/nix` also lets you set
`wxallowed` on that mount in `/etc/fstab` while keeping root strict. To
build Node locally, keep the Nix build directory on that mount and add
`extra-system-features = openbsd-wxneeded` to the Nix settings below.

Back as the regular user:

```sh
sh nix-*-x86_64-openbsd/install --no-daemon \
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

Single-user Nix manages its store and profiles. OpenBSD continues to manage
the kernel, base system and services.

If an import reports `No space left on device`, free space on the filesystem
holding `/nix/store` and retry the import. On a 4 GiB OpenBSD 8.0 VM, both
Nix 2.36.0 and 2.36.1 returned status 1 and left the incomplete path
unregistered. The same signed path passed verification after the retry.

### Experimental daemon trial

On a separate stock OpenBSD 8.0 VM, a root-owned installation of Nix 2.36.1
used two dedicated build accounts in the `nixbld` group and the following
`/etc/rc.d/nix_daemon` script. The default profile and accounts were
provisioned separately. The single-user installer does not set them up.

```sh
#!/bin/ksh
daemon="/nix/var/nix/profiles/default/bin/nix-daemon"
. /etc/rc.d/rc.subr
rc_bg=YES
rc_reload=NO
rc_cmd "$1"
```

The service started at boot. A regular user with `NIX_REMOTE=daemon`
verified a signed cache path and ran builds before and after
`rcctl restart nix_daemon`. Both builds ran as `_nixbld1`. The trial also
checked that `rcctl stop nix_daemon` stopped the service.

## Convert an existing installation

[Single-user Nix](#install-nix-alongside-the-stock-system) runs alongside stock
OpenBSD. Converting the base system in place is [planned](roadmap.md#existing-installations).

## Install a managed system

Build an amd64 UEFI installer USB from your host configuration. It carries the
complete system and works offline on the target. The installation erases the
selected disk.

### Choose the disk layout

The managed installer creates an EFI partition and an FFS root, optionally
encrypted. Choose a disk with room for the Nix store, local builds and retained
generations. The store lives on root because the loader reads the kernel from
`/nix/store` and the kernel starts init there before other filesystems mount.

By default, OpenBSD prevents programs from mapping memory that is both
writable and executable. Enabling `security.wxneeded.enable` on this layout
makes an exception for `WXNEEDED` executables across the root filesystem,
including those a user puts in their home directory. If only builds need the
exception, enable it in the [temporary builder](vm.md#temporary-builder).
See [host configuration](configuration.md#programs-that-need-writable-executable-memory).

### Build and boot the installer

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

The [release registries](../pkgs/openbsd/errata) list patches by
package. Kernel updates take effect after reboot. To track errata independently
of your nix-openbsd pin, generate a registry in your configuration repository.

```sh
nix run --inputs-from . nix-openbsd#update-errata -- openbsd-errata.json
```

```nix
{
  openbsd.errata = ./openbsd-errata.json;
}
```

Keep the JSON file with your configuration. Its release must match your
OpenBSD sources. Patches under `unassigned` still need package integration.

A generation contains the kernel, userland and system configuration.
To change `openbsd.release`, run `nixos-rebuild boot` and reboot.
To return to the previous generation, run `nixos-rebuild boot --rollback`
and reboot. Home directories, service data and disk boot files live outside
the store. See [upgrade status](status.md#limitations) for tested releases.
