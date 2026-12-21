"""Run a host command with a temporary native OpenBSD builder."""

import base64
import json
import os
import shlex
import signal
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from urllib.parse import urlencode

import pexpect


def configure(guest, public_key, wxneeded=False):
    guest.expect_exact("login:")
    guest.sendline("root")
    guest.expect_exact("Password:")
    guest.sendline("toor")
    guest.expect(r"root@|[\w.-]+# ")
    guest.sendline("stty -echo; PS1=; PS2=; printf '\\nVM_READY\\n'")
    guest.expect(r"\nVM_READY\r*\n")

    # sd1 is a new sparse disk attached to this VM. Move /nix there so
    # toolchains and build directories can grow independently of the boot disk.
    mount_options = "async,wxallowed" if wxneeded else "async"
    commands = [
        "/etc/rc.d/nix_daemon stop",
        # Minimal images can lack the localhost entries expected by package tests.
        (
            "test -e /etc/hosts || test -L /etc/hosts || "
            "(umask 022; printf '%s\\n' '::1 localhost' '127.0.0.1 localhost' > /etc/hosts)"
        ),
        "echo '/ *' | disklabel -w -A -T- sd1",
        "newfs /dev/rsd1a",
        "mkdir -p /mnt && mount -o async /dev/sd1a /mnt",
        "cp -a /nix/store /mnt/store",
        "mkdir -p /mnt/var/nix/builds",
        "cp -a /nix/var/nix/db /nix/var/nix/profiles /mnt/var/nix/",
        f"umount /mnt && mount -o {mount_options} /dev/sd1a /nix",
        "mkdir -p -m 700 /root/.ssh",
    ]
    # Restrict the forwarded SSH service to the Nix protocol.
    command = "env TMPDIR=/nix/var/nix/builds /run/current-system/sw/bin/nix-daemon --stdio"
    if wxneeded:
        command += " --option extra-system-features openbsd-wxneeded"
    key = f'restrict,command="{command}" {public_key}'
    commands += [
        f"echo {shlex.quote(key)} > /root/.ssh/builder_key",
        "chmod 600 /root/.ssh/builder_key",
        (
            '"$(command -v sshd)" -f /dev/null -p 2223 -h /etc/ssh/ssh_host_ed25519_key '
            "-o AuthorizedKeysFile=/root/.ssh/builder_key -o AuthenticationMethods=publickey "
            "-o PermitRootLogin=prohibit-password -o PidFile=/tmp/builder-sshd.pid"
        ),
    ]
    for command in commands:
        guest.sendline(command + "; printf '\\nVM_STATUS=%s\\n' \"$?\"")
        guest.expect(r"\nVM_STATUS=(\d+)\r*\n")
        if guest.match[1] != "0":
            raise RuntimeError(f"Builder setup failed at {command.split()[0]}:\n{guest.before.strip()}")
    guest.sendline("cat /etc/ssh/ssh_host_ed25519_key.pub")
    guest.expect(r"(ssh-ed25519 [A-Za-z0-9+/=]+)\s")
    return base64.b64encode(guest.match[1].encode()).decode()


def run(command, state, scratch, wxneeded=False):
    tools = os.environ | {"PATH": "@tools@" + os.pathsep + os.environ.get("PATH", os.defpath)}
    nix = ["nix", "--extra-experimental-features", "nix-command"]
    store = subprocess.check_output([*nix, "store", "info", "--json"], env=tools)
    if json.loads(store).get("trusted") is False:
        raise RuntimeError("a trusted Nix user is required to select a temporary builder")
    launcher = state / "launcher"
    subprocess.run(
        ["nix-build", "@project@/compat.nix", "-A", "packages.@system@.builder-vm", "--out-link", launcher],
        env=tools,
        stdout=subprocess.DEVNULL,
        check=True,
    )
    key = state / "key"
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "builder", "-f", key], env=tools, check=True)
    disk = scratch / "store.raw"
    with disk.open("xb") as file:
        file.truncate(64 * 1024**3)
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    print("Starting a temporary amd64 OpenBSD builder...", file=sys.stderr, flush=True)
    guest = pexpect.spawn(
        str(launcher / "bin/run-openbsd-native-vm"),
        [
            "-drive",
            "if=none,format=raw,id=store,file=store.raw",
            "-device",
            "virtio-blk-pci,drive=store",
        ],
        cwd=scratch,
        env=tools | {"NIX_VM_STATE_DIR": str(state), "NIX_VM_SSH_PORT": str(port)},
        encoding="utf-8",
        codec_errors="replace",
        timeout=900,
    )
    try:
        host_key = configure(guest, key.with_suffix(".pub").read_text().strip(), wxneeded)
        options = urlencode({"ssh-key": str(key), "base64-ssh-public-host-key": host_key})
        address = f"ssh-ng://root@127.0.0.1:{port}"
        probe_env = tools | {
            "NIX_SSHOPTS": "-F /dev/null -oBatchMode=yes -oIdentitiesOnly=yes "
            "-oIdentityAgent=none -oStrictHostKeyChecking=yes -oConnectTimeout=5"
        }
        # sshd forks before it is ready to accept the build hook's connection.
        for attempt in range(10):
            ready = subprocess.run(
                [*nix, "store", "info", "--store", f"{address}?{options}"],
                env=probe_env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
                text=True,
                check=False,
            )
            if ready.returncode == 0:
                break
            if attempt == 9:
                raise RuntimeError(f"Cannot connect to the OpenBSD builder:\n{ready.stderr.strip()}")
            time.sleep(1)
        configured = subprocess.check_output([*nix, "config", "show", "builders"], env=tools, text=True)
        machines = state / "machines"
        features = "big-parallel,openbsd-wxneeded" if wxneeded else "big-parallel"
        machines.write_text(f"{address} x86_64-openbsd {key} 1 1 {features} - {host_key}\n{configured}")
        env = os.environ | {
            "NIX_CONFIG": os.environ.get("NIX_CONFIG", "") + f"\nbuilders = @{machines}\n",
            "NIX_SSHOPTS": "-oAddKeysToAgent=no " + os.environ.get("NIX_SSHOPTS", ""),
        }
        try:
            result = subprocess.run(command, env=env, check=False)
        except FileNotFoundError:
            print(f"with-builder: command not found: {command[0]}", file=sys.stderr)
            return 127
        except PermissionError:
            print(f"with-builder: cannot execute: {command[0]}", file=sys.stderr)
            return 126
        return result.returncode if result.returncode >= 0 else 128 - result.returncode
    except (pexpect.TIMEOUT, pexpect.EOF) as error:
        raise RuntimeError(f"OpenBSD builder failed to start:\n{(guest.before or '')[-2000:]}") from error
    finally:
        guest.kill(signal.SIGTERM)
        try:
            guest.expect(pexpect.EOF, timeout=15)
        except pexpect.TIMEOUT:
            guest.kill(signal.SIGKILL)
        guest.wait()
        guest.close()


if __name__ == "__main__":
    command = sys.argv[1:]
    wxneeded = command[:1] == ["--wxneeded"]
    if wxneeded:
        command = command[1:]
    if not command or command[0] in ("-h", "--help"):
        missing = not command
        print("Usage: with-builder [--wxneeded] COMMAND [ARG ...]", file=sys.stderr if missing else sys.stdout)
        sys.exit(2 if missing else 0)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        cache = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "nix-openbsd"
        cache.mkdir(parents=True, exist_ok=True)
        # Nix builder specifications require a key path without whitespace.
        with (
            tempfile.TemporaryDirectory(prefix="nix-openbsd-builder.", dir="/tmp") as state,
            tempfile.TemporaryDirectory(prefix="builder-", dir=cache) as scratch,
        ):
            sys.exit(run(command, Path(state), Path(scratch), wxneeded))
    except KeyboardInterrupt:
        sys.exit(130)
    except (RuntimeError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"with-builder: {error}")
