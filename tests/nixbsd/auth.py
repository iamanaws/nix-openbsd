"""Host-side authentication checks; only the disposable VM is modified."""

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import Guest, cross_vm_env, free_port


def restart(guest, name):
    service = "/etc/rc.d/" + name
    guest.run(f'{service} check && {service} stop && {{ {service} check; test "$?" -eq 1; }}')
    guest.run(f"{service} start")
    guest.run(f"(for i in 1 2 3 4 5; do {service} check && exit 0; sleep 1; done; exit 1)")


def main():
    runner, ssh, askpass, native_id = sys.argv[1:]
    work = Path(tempfile.mkdtemp(prefix="nixbsd-openbsd-auth."))
    try:
        port = free_port()
        env = cross_vm_env(work) | {"QEMU_NET_OPTS": f"hostfwd=tcp:127.0.0.1:{port}-:22"}
        deadline = time.monotonic() + int(os.environ.get("OPENBSD_VM_TIMEOUT", "300"))
        with Guest(runner, work, work / "console.log", timeout=300, deadline=deadline, env=env) as guest:
            guest.timeout = 60
            print("Serial root login passed", flush=True)
            guest.run('test "$(cat /tmp/service-probe-result)" = SERVICE_PROBE_OK')
            print("Service user, groups, environment, directory and limits passed", flush=True)
            restart(guest, "argument_probe")
            print("Service process matching with command-line arguments passed", flush=True)
            guest.run("cd /tmp && su -s /bin/sh nobody -c 'test \"$(id -un)\" = nobody'")
            guest.send("su -s /bin/sh nobody -c 'su root -c id' </dev/null")
            guest.expect(b"not in group wheel")
            guest.run('test "$?" -eq 1')
            restart(guest, "sshd")
            print("SSH service stop/start passed", flush=True)

            guest.send("su - bestie")
            guest.expect_prompt("bestie")
            guest.run('test "$(id -un)" = bestie')
            guest.run('passwd root; test "$?" -eq 1')
            guest.send("passwd bestie")
            guest.expect(rb"Old password:")
            guest.send("toor")
            guest.expect(rb"New password:")
            guest.send("VmTest-New9!")
            guest.expect(rb"Retype new password:")
            guest.send("VmTest-New9!")
            guest.expect_prompt("bestie")
            guest.run('test "$?" = 0')

            guest.send("su - root")
            guest.expect(rb"Password:")
            guest.send("incorrect-test-password")
            guest.expect(rb"Sorry")
            guest.expect_prompt("bestie")
            guest.send("su - root")
            guest.expect(rb"Password:")
            guest.send("toor")
            guest.expect_prompt("root")
            guest.run('test "$(id -u)" = 0')
            print("su password authentication and wheel restriction passed", flush=True)

            result = subprocess.run(
                [
                    ssh,
                    "-F",
                    "/dev/null",
                    "-p",
                    str(port),
                    "-o",
                    "StrictHostKeyChecking=no",
                    "-o",
                    f"UserKnownHostsFile={work}/known_hosts",
                    "-o",
                    "GlobalKnownHostsFile=/dev/null",
                    "-o",
                    "ConnectTimeout=15",
                    "-o",
                    "NumberOfPasswordPrompts=1",
                    "-o",
                    "PreferredAuthentications=password",
                    "-o",
                    "PubkeyAuthentication=no",
                    "bestie@127.0.0.1",
                    f'test "$({native_id} -un)" = bestie && {native_id} -Gn | grep -w wheel',
                ],
                env=os.environ | {"SSH_ASKPASS": askpass, "SSH_ASKPASS_REQUIRE": "force"},
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=max(1, min(45, deadline - time.monotonic())),
                check=False,
            )
            (work / "ssh.log").write_text(result.stdout + result.stderr)
            if result.returncode:
                raise RuntimeError(f"SSH login using the changed password failed:\n{result.stderr}")
            print("SSH login using the changed password passed", flush=True)
            print("OpenBSD authentication and service tests passed.", flush=True)
    except Exception:
        if (work / "console.log").exists():
            print((work / "console.log").read_text(errors="replace")[-12000:], file=sys.stderr)
        raise
    finally:
        if os.environ.get("OPENBSD_VM_KEEP_TMP") == "1":
            print(f"OpenBSD authentication test files: {work}", file=sys.stderr)
        else:
            shutil.rmtree(work)


if __name__ == "__main__":
    # Unwind through finally on interruption, terminating only this test's VM.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    main()
