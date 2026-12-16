"""Install a serial-console test host from a read-only USB image and cold boot it."""

import argparse
import secrets
import shutil
import tempfile
from contextlib import contextmanager
from pathlib import Path

import pexpect


@contextmanager
def machine(state, firmware, installer=None):
    args = [
        "-accel",
        "kvm",
        "-m",
        "2048",
        "-smp",
        "2",
        "-nic",
        "none",
        "-nographic",
        "-monitor",
        "none",
        "-device",
        "virtio-rng-pci",
        "-drive",
        f"if=pflash,format=raw,readonly=on,file={firmware}/OVMF_CODE.fd",
        "-drive",
        f"if=pflash,format=raw,file={state}/efi.fd",
        "-drive",
        f"file={state}/target.img,if=virtio,format=raw",
    ]
    if installer:
        args += [
            "-device",
            "qemu-xhci",
            "-drive",
            f"file={installer},if=none,id=usb,format=raw,readonly=on",
            "-device",
            "usb-storage,drive=usb,bootindex=1",
        ]
    guest = pexpect.spawn("qemu-system-x86_64", args, encoding="utf-8", codec_errors="replace", timeout=180)
    try:
        yield guest
    finally:
        guest.close(force=True)


def install(guest, password):
    guest.expect_exact("(S)hell")
    guest.send("s\r")
    guest.expect_exact("# ")
    guest.send("cd /dev && sh MAKEDEV sd1 && mount -r /dev/sd1a /mnt\r")
    guest.expect_exact("# ")

    def choose(disk):
        guest.send("sh /mnt/install\r")
        guest.expect_exact("Target disk: ")
        guest.send(disk + "\r")

    choose("sd1")
    guest.expect_exact("Unknown target.")
    choose("sd0")
    guest.expect_exact("Type 'erase sd0' to continue: ")
    guest.send("cancel\r")
    guest.expect_exact("Cancelled.")
    choose("sd0")
    guest.expect_exact("Type 'erase sd0' to continue: ")
    guest.send("erase sd0\r")
    if password:
        for _ in range(2):
            guest.expect_exact("passphrase:")
            guest.send(password + "\r")
    guest.expect_exact("Installation complete.")
    guest.send("halt -p\r")
    guest.expect_exact("The operating system has halted.")


def cold_boot(guest, password):
    if password:
        guest.expect_exact("Passphrase:")
        guest.send(password + "\r")
    guest.expect_exact("login:")
    guest.send("root\r")
    guest.expect_exact("Password:")
    guest.send("toor\r")
    guest.expect(r"root@|[\w.-]+# ")
    # The two halves only appear together when the command succeeds.
    guest.send(
        'mount | grep " on /boot/efi " && nixos-rebuild list-generations && '
        "nixos-rebuild dry-activate --store-path /run/current-system && "
        'echo INSTALL_"PASSED"\r'
    )
    guest.expect_exact("INSTALL_PASSED")
    guest.send("shutdown -p now\r")
    guest.expect(pexpect.EOF)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("image", type=Path)
    parser.add_argument(
        "--firmware", required=True, type=Path, help="directory containing the OVMF code and variable store"
    )
    parser.add_argument("--encrypted", action="store_true")
    args = parser.parse_args()
    password = secrets.token_hex(16) if args.encrypted else None
    with tempfile.TemporaryDirectory() as directory:
        state = Path(directory)
        shutil.copyfile(args.firmware / "OVMF_VARS.fd", state / "efi.fd")
        with (state / "target.img").open("xb") as disk:
            disk.truncate(5 * 1024**3)
        with machine(state, args.firmware, args.image.resolve(strict=True)) as usb:
            install(usb, password)
        with machine(state, args.firmware) as system:
            cold_boot(system, password)
