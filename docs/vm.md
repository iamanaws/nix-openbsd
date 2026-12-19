# Run the native VM

Follow the [quick start](../README.md#quick-start) or use `nix run .` from a checkout.

The launcher assembles an amd64 image from package outputs; images stay outside
the binary cache. The first guest package build may also fetch sources and inputs.

## Hosts

| Host | Execution | Validation |
| --- | --- | --- |
| x86_64 Linux | KVM when accessible, otherwise TCG. | Boot, services and persistence passed with both on 2026-10-26. |
| ARM64 Linux | TCG emulating amd64. | Evaluation only; hardware testing pending. |
| Apple Silicon macOS | TCG emulating amd64. | Evaluation only; hardware testing pending. |

All hosts share the amd64 package set. Emulation is slower. Image assembly runs
on Linux; macOS needs an `aarch64-linux` builder, such as nix-darwin's Linux
builder. Its launcher and QEMU run on macOS.
Native arm64 OpenBSD is [future work](roadmap.md#host-validation-and-arm64-openbsd).

## Temporary builder

`with-builder` runs a command in your current directory with an amd64 OpenBSD
VM available to Nix. From a nix-openbsd checkout:

```sh
nix run .#with-builder -- nix build .#packages.x86_64-openbsd.hello
```

For builds that run a `WXNEEDED` executable, opt in on the VM's temporary
`/nix` filesystem:

```sh
nix run .#with-builder -- --wxneeded nix build .#legacyPackages.x86_64-openbsd.nodejs
```

To build a host configuration, run this from the flake that pins nix-openbsd.

```sh
nix run --inputs-from . nix-openbsd#with-builder -- nixos-rebuild build --flake .#my-openbsd
```

The VM boots the pinned OpenBSD release. For the duration of the command,
Nix can use the project's signed cache and the VM alongside your configured
builders. The VM is removed when the command exits. On multi-user Nix,
selecting a temporary builder requires a trusted user.

## Releases

The validated baseline is OpenBSD 8.0. To stay on that release:

```sh
nix run github:iamanaws/nix-openbsd/openbsd-8.0#native-vm
```

Use the same tag in package references. New OpenBSD releases get separate tags
after validation.

The [native configuration template](configuration.md#create-a-configuration)
defaults to 8.0. To target 7.9, set `openbsd.release = "7.9";` in
`configuration.nix`.

## Access and shutdown

Both `bestie` and `root` use the public password `toor`.
Connect from the host with:

```sh
ssh -p 2222 bestie@127.0.0.1
```

The reference web demo is at http://127.0.0.1:8080/, through relayd to httpd.
Inside the VM, run `shutdown -p now` to stop it. If unresponsive, press Ctrl+A,
release, then X to force QEMU to exit.

## Resources

Set these variables before launching:

| Variable | Default |
| --- | --- |
| `NIX_VM_CORES` | `2` |
| `NIX_VM_CPU` | QEMU's default CPU model |
| `NIX_VM_MEMORY` | `4096` MiB |
| `NIX_VM_HTTP_PORT` | `8080` |
| `NIX_VM_SSH_PORT` | `2222` |
| `NIX_VM_STATE_DIR` | `openbsd-native-vm/` |
| `NIX_VM_ACCEL` | `auto`: KVM on compatible Linux hosts, otherwise TCG |
| `NIX_VM_DISK_READ_BPS` | `41943040`, or 40 MiB/s |
| `NIX_VM_DISK_WRITE_BPS` | `20971520`, or 20 MiB/s |

For example:

```sh
NIX_VM_CORES=8 NIX_VM_MEMORY=8192 nix run github:iamanaws/nix-openbsd
```

Guest builds use available CPUs, one package at a time. Disk limits apply to
the running VM. Image builds use the host Nix daemon.

With KVM, set `NIX_VM_CPU=host` to test CPU features such as Intel IBT in
the [temporary builder](../tests/native/README.md#temporary-builder).
Set `NIX_VM_ACCEL=tcg` to test emulation on x86_64 Linux.

## Persistent state

The state directory holds the writable disk. Its `base-image` link retains the
backing image through GC. A new launcher preserves existing state; use
[system updates](configuration.md#update) to update an installed VM.

To start fresh, shut down and run from the launch directory.
This deletes the VM and every file saved inside it:

```sh
rm -rf openbsd-native-vm/
nix run --refresh github:iamanaws/nix-openbsd
```

Use your chosen directory if you set `NIX_VM_STATE_DIR`.

## Raw disk export

Build the native amd64 UEFI disk as a raw image:

```sh
nix build .#native-raw-image --out-link result-raw
```

The output contains `disk.img` with GPT, an EFI system partition followed by
the OpenBSD root partition. It has the same system and 4 GiB root filesystem as
`native-system-image`. [Personal configurations](configuration.md#build-images)
can export their own images and choose a root filesystem size. A larger target
disk does not automatically enlarge root.

Before booting or writing a private copy to media, fill its reserved random-seed
sector with fresh host entropy. On Linux:

```sh
cp result-raw/disk.img disk.img
chmod 600 disk.img
dd if=/dev/urandom of=disk.img bs=512 count=1 \
  seek="$(( $(cat result-raw/random-seed-offset) / 512 ))" conv=notrunc status=none
```

Test the export through QEMU with the existing fresh-boot and restart checks:

```sh
nix run .#test-native-vm -- --raw-image
```

The test boots a private overlay backed by `disk.img` and supplies a fresh seed
before first boot.

## Physical USB boot

The raw image contains an installed amd64 UEFI system. By default it has a
4 GiB root filesystem and a 64 MiB EFI partition. Set `rootSize` to change
the root capacity.

Create a [personal configuration](configuration.md#build-images), select `pc0`
for a keyboard and display, and configure root and EFI by DUID. Set your own
account credentials. The template uses DHCP and resolvd for DNS; Ethernet is
the simplest first test. Wireless firmware and configuration need separate
preparation.

Build `result-raw`, make a private copy and fill its seed as above. On Linux,
identify the USB stick, unmount its mounted partitions, and write the image to
the **whole device**. This erases the selected stick:

```sh
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS
sudo dd if=disk.img of=/dev/disk/by-id/usb-REPLACE_WITH_YOUR_DEVICE \
  bs=4M status=progress conv=fsync
```

On OpenBSD, use the corresponding whole-disk raw device, such as `/dev/rsd2c`,
after checking `sysctl hw.disknames` and `disklabel sd2`:

```sh
doas dd if=disk.img of=/dev/rsd2c bs=1m
sync
```

This follows OpenBSD's [USB writing procedure](https://www.openbsd.org/faq/faq4.html#Download).
Select the stick in the firmware's UEFI boot menu. After login, check `dmesg`,
`mount`, `df -h /`, network connectivity and `nix --version`. Create a file,
reboot, and check that it persists. Keep the machine's existing installation
untouched while testing from USB.

## Disk expansion

For a new disk, choose `rootSize` in your
[image configuration](configuration.md#build-images). Changing it does not resize
an installed system.

Check the layout with `fdisk` first. The root partition must have free space
after it to grow.

To grow an existing image's root, back up its data and boot another OpenBSD
system with `fdisk`, `disklabel`, `growfs` and `fsck_ffs` available.
Keep the target filesystems unmounted throughout the changes. The
following example assumes the target is `sd1`; verify its DUID and partitions:

```sh
disklabel sd1
fdisk -v sd1
fsck_ffs -fp /dev/rsd1a
fsck_ffs -fn /dev/rsd1a
disklabel sd1 > disklabel.before
fdisk -v sd1 | sed '/^Secondary GPT:/,$d' > gpt.primary
```

The preen pass also normalizes the final cylinder-group summary from `makefs`.
The read-only check must then report no errors.
Resolve any filesystem errors before changing partitions. Keep these backups on
another disk. Restore the primary GPT description so
[`fdisk`](https://man.openbsd.org/OpenBSD-8.0/fdisk.8) writes both GPT copies for
the larger disk, retaining the partition UUIDs:

```sh
fdisk -f /dev/zero -R sd1 gpt.primary
fdisk -f /dev/zero -e sd1
```

The zero bootcode is suitable for this UEFI disk. In the editor, use `edit 1`
for the OpenBSD partition in a new export. Preserve
its type, starting offset and name; set its size to `*`, then `write` and `quit`.
Verify the partition number before editing. Leave the EFI partition unchanged.

Enlarge partition `a` with [`disklabel`](https://man.openbsd.org/OpenBSD-8.0/disklabel.8):

```sh
disklabel -E sd1
```

Use `b` to set the OpenBSD bounds to the starting offset and size printed by
`fdisk` for the enlarged OpenBSD partition. Then use `c a`, enter `*` for its
size, followed by `w` and `q`. Keep partition `a`'s starting offset,
the disk's DUID and partition `i` unchanged. Check the resulting label before
growing the filesystem:

```sh
disklabel sd1
growfs -N /dev/rsd1a
growfs /dev/rsd1a
fsck_ffs -fp /dev/rsd1a
fsck_ffs -fn /dev/rsd1a
```

[`growfs`](https://man.openbsd.org/OpenBSD-8.0/growfs.8) supports unmounted
filesystems only and requires a filesystem check afterwards. Repair any reported
errors before mounting. Reboot from the target, check `df -h /` and verify data,
root/EFI mounts and retained generations.

## Binary cache

The guest daemon configures the standard Nix cache and `nix-openbsd.cachix.org`.
The release cache retains native packages, the system, Nix, toolchains and
bootstrap seeds. It also retains the amd64 bootloader, MAKEDEV and device
tree used to assemble images on other hosts. Images and build history stay local.
