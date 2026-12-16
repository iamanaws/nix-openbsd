# Run from the stock bsd.rd shell with the installer mounted at /mnt.
set -eu
fail() { echo "$*" >&2; exit 1; }

media=/mnt
target=/mnt2
root_id='@rootId@'
efi_id='@efiId@'
media_id='@mediaId@'

disks() { sysctl -n hw.disknames | sed 's/,/ /g'; }
make_devices() { (cd /dev && sh MAKEDEV "$1"); }
set_id() {
    [ -n "$2" ] || return 0
    (echo i; echo "$2"; echo w; echo q) | disklabel -E "$1"
    disklabel "$1" | grep -q "^duid: $2$" || fail "Could not set disk ID on $1."
}

mounts=$(mount)
source=$(echo "$mounts" | sed -n 's,^/dev/\([a-z]*[0-9]*\)a on /mnt .*,\1,p')
if [ -z "$source" ] || ! disklabel "$source" | grep -q "^duid: $media_id$"; then
    fail "Mount the installer partition at /mnt first."
fi
case "$mounts" in *" on $target "*) fail "$target is in use." ;; esac
echo "Checking system.tgz..."
expected=$(cat "$media/system.sha256")
actual=$(sha256 -q "$media/system.tgz")
[ -n "$expected" ] && [ "$actual" = "$expected" ] ||
    fail "The system archive checksum does not match."

available=
devices=$(disks)
for entry in $devices; do
    name=${entry%:*}
    [ "$name" != "$source" ] || continue
    case "$name" in sd[0-9]*|wd[0-9]*) ;; *) continue ;; esac
    make_devices "$name"
    echo "Device: $name"
    disklabel "$name" | sed -n '/^disk:/p; /^label:/p; /^total sectors:/p'
    available="$available $name"
done
[ -n "$available" ] || fail "No target disk found."
echo -n "Target disk: "
read -r disk
case " $available " in *" $disk "*) [ -n "$disk" ] || exit 1 ;; *) fail "Unknown target." ;; esac
case "$mounts" in *"/dev/$disk"[a-p]" on "*) fail "$disk is mounted." ;; esac
if [ -z "$root_id" ] && [ "$disk" != sd0 ]; then
    fail "This configuration requires sd0. Configure disk IDs to install on another disk."
fi
for entry in $devices; do
    [ "${entry%:*}" != "$disk" ] || continue
    id=${entry#*:}
    [ -z "$id" ] || { [ "$id" != "$efi_id" ] && [ "$id" != "$root_id" ]; } ||
        fail "Disk ID $id is in use on ${entry%:*}."
done
encrypted=false
if [ "$root_id" != "$efi_id" ]; then encrypted=true; fi
echo "Install with encrypted root: $encrypted"
echo -n "Type 'erase $disk' to continue: "
read -r answer
[ "$answer" = "erase $disk" ] || fail "Cancelled."

sector_size=$(disklabel "$disk" | sed -n 's/^bytes\/sector: *//p')
case "$sector_size" in 512|4096) ;; *) fail "Unsupported sector size: $sector_size";; esac
fdisk -gy -b "$((260 * 1024 * 1024 / sector_size))" "$disk"
volume=$disk
if "$encrypted"; then
    echo 'RAID *' | disklabel -w -A -T- "$disk"
    set_id "$disk" "$efi_id"
    before=$(disks)
    bioctl -c C -l "/dev/${disk}a" softraid0
    volume=
    for entry in $(disks); do
        name=${entry%:*}
        case " $before " in *" $name:"*) continue ;; esac
        [ -z "$volume" ] || fail "Multiple new disks attached."
        volume=$name
    done
    [ -n "$volume" ] || fail "The encrypted disk did not attach."
    make_devices "$volume"
    disklabel "$volume" | grep -q '^label: SR CRYPTO' || fail "Unexpected volume: $volume"
    dd if=/dev/zero of="/dev/r${volume}c" bs=1m count=1
    fdisk -iy "$volume"
fi
echo '/ *' | disklabel -w -A -T- "$volume"
set_id "$volume" "$root_id"
newfs "/dev/r${volume}a"
newfs_msdos "/dev/r${disk}i"
mkdir -p "$target"
mount "/dev/${volume}a" "$target"
(cd "$target" && tar -xzpf "$media/system.tgz")
(cd "$target/dev" && cp /dev/MAKEDEV . && sh MAKEDEV all)
(umask 077
 dd if=/dev/random of="$target/etc/random.seed" bs=512 count=1
 dd if=/dev/random of="$target/var/db/host.random" bs=65536 count=1)
installboot -cr "$target" "$volume"
# Leave the installed filesystem mounted until shutdown, as bsd.rd does.
sync
echo "Installation complete. Run halt -p, remove the installer, and boot the installed system."
