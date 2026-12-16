"""Test native packages in a fresh VM, optionally including public system updates."""

import argparse
import json
import os
import re
import secrets
import shlex
import shutil
import socket
import subprocess
import sys
from pathlib import Path
from urllib.request import urlopen

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import FETCH, SOURCE, Guest, closure, free_port, serve_payload, vm_workspace


def run_phase(work, phase, command, args):
    log = work / f"{phase}.log"
    http_port, ssh_port = free_port(), free_port()
    extra = ["-cpu", "host"] if args.host_cpu else []
    with Guest(
        args.launcher or work / "launcher",
        work / "state",
        log,
        args.timeout,
        extra,
        defer_login=True,
        http_port=http_port,
        ssh_port=ssh_port,
    ) as guest:
        guest.login("bestie")
        guest.run('test "$(id -un)" = bestie')
        guest.logout()
        guest.login()
        if b"initial setsid() failed" in log.read_bytes():
            raise RuntimeError(f"Init failed to reuse the activation session; see {log}")
        guest.run(command)
        if phase in ("fresh", "restart"):
            with urlopen(f"http://127.0.0.1:{http_port}/", timeout=10) as response:
                if b"NixBSD" not in response.read():
                    raise RuntimeError("Unexpected HTTP response")
        with socket.create_connection(("127.0.0.1", ssh_port), timeout=10) as ssh:
            if not ssh.recv(256).startswith(b"SSH-2.0-"):
                raise RuntimeError("Missing SSH banner")
        # Exercise shutdown as the regular console user.
        guest.logout()
        guest.login("bestie")
    console = log.read_bytes()
    # The inherited pre-stop hook may report an already-exited daemon.
    warnings = re.sub(rb"/etc/rc.d/nix_daemon: kill: [0-9]+: No such process\r?\n", b"", console)
    for warning in (
        b"initial setsid() failed",
        b"Stack size hard limit",
        b"client-specified setting 'trusted-public-keys'",
        b"mkdir: cannot create directory '/var/run/dev.db'",
        b"SUMMARY INFORMATION BAD",
        b"SALVAGE?",
        b"hostname: sethostname: Operation not permitted",
        b"cannot write random seed",
        b"/etc/rc.d/vmd: not found",
        b"cannot open hd0a:/etc/random.seed",
        b"random seed is being reused",
        b"Use of uninitialized value",
        b"unknown root shell",
        b"/etc/netstart: No such file",
        b"openssl: generating isakmpd RSA keys... failed",
        b"openssl: generating iked ECDSA keys... failed",
        b"savecore: not found",
        b"vi.recover: not found",
        b"No such process",
        b"less: command not found",
        b"WARNING: / was not properly unmounted",
    ):
        if warning in warnings:
            raise RuntimeError(f"{phase}: unexpected warning {warning!r}")
    print(f"PASS {phase}: guest checks and SSH", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--keep", action="store_true", help="keep test disks")
    parser.add_argument("--timeout", type=int, default=3600, help="seconds per guest phase")
    parser.add_argument("--public-ref", help="test a published flake without preloading sources")
    parser.add_argument(
        "--system-workflow",
        action="store_true",
        help="also test native builds, switching and rollback from this checkout",
    )
    image = parser.add_mutually_exclusive_group()
    image.add_argument("--launcher", type=Path, help="use an already built native VM launcher")
    image.add_argument("--raw-image", action="store_true", help="boot the raw disk export")
    parser.add_argument("--host-cpu", action="store_true", help="test with KVM and the host CPU")
    parser.add_argument("--builders", help="host image builders; an empty string builds locally")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    if (args.host_cpu or os.environ.get("NIX_VM_ACCEL") == "kvm") and (
        os.uname().machine != "x86_64" or not os.access("/dev/kvm", os.R_OK | os.W_OK)
    ):
        parser.error("KVM requires an amd64 host with read and write access to /dev/kvm")
    with vm_workspace("vm-test", args.keep) as work:
        run(args, work)
    print("NATIVE_VM_PASS", flush=True)


def run(args, work):
    source = args.public_ref or f"path:{SOURCE}"
    targets = ["--impure", "--file", str(SOURCE / "tests/targets.nix"), "--argstr", "flakeRef", source]
    if not args.launcher:
        target = [*targets, "rawLauncher"] if args.raw_image else [f"{source}#native-vm"]
        command = ["nix", "build", "--accept-flake-config", *target, "--cores", "2", "--max-jobs", "1"]
        if args.builders is not None:
            command.extend(["--builders", args.builders])
        subprocess.run([*command, "-o", work / "launcher"], check=True)
    mode = "public" if args.public_ref else "workflow" if args.system_workflow else "vm"
    selection = json.dumps({"vm": mode})
    vm = json.loads(
        subprocess.check_output(["nix", "eval", "--json", *targets, "--argstr", "selection", selection, "vmPaths"])
    )
    payload = work / "public"
    for name in vm["files"]:
        shutil.copyfile(Path(__file__).with_name(name), payload / name)
    if mode == "workflow":
        (payload / "roots").write_text("".join(path + "\n" for path in vm["sources"]))
    paths = closure(*vm["sources"]) if vm["sources"] else None
    if paths and Path(vm["system"]).exists():
        paths -= closure(vm["system"])
    if args.host_cpu:
        os.environ["NIX_VM_ACCEL"] = "kvm"
    with serve_payload(payload, paths) as url:
        for phase in vm["phases"]:
            command = ["bash", "/root/boot.sh", phase, mode]
            fetch = ""
            if phase == "fresh":
                command += [
                    url,
                    vm["ref"],
                    vm["system"],
                    vm["sqliteUtils"],
                    secrets.token_hex(12),
                    vm["personalSystem"],
                ]
                fetch = f"{FETCH} {url}/boot.sh -o /root/boot.sh && "
            run_phase(work, phase, fetch + shlex.join(command), args)


if __name__ == "__main__":
    main()
