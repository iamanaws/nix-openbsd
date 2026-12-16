"""Check native doas authentication, permissions and generation rollback."""

import errno
import grp
import os
import pty
import pwd
import re
import select
import shlex
import signal
import stat
import time
from pathlib import Path

from service_checks import check_service, run

DOAS = "/run/wrappers/bin/doas"


def user(name, *args, exit_code=0):
    return run("su", "-l", name, "-c", shlex.join(list(map(str, args))), exit_code=exit_code)


def authenticate(password, success, tools):
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp("su", ["su", "-l", "bestie", "-c", shlex.join([DOAS, str(tools / "id"), "-u"])])
    output = b""
    answered = 0
    status = None
    try:
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            if select.select([fd], [], [], 0.2)[0]:
                try:
                    data = os.read(fd, 4096)
                except OSError as error:
                    if error.errno != errno.EIO:
                        raise
                    break
                if not data:
                    break
                output += data
                prompts = len(re.findall(rb"password: ", output))
                while answered < prompts:
                    os.write(fd, password.encode() + b"\n")
                    answered += 1
            done, child_status = os.waitpid(pid, os.WNOHANG)
            if done:
                status = child_status
                break
        else:
            raise TimeoutError("doas authentication did not finish")
        if status is None:
            _, status = os.waitpid(pid, 0)
        assert answered > 0, output
        assert os.waitstatus_to_exitcode(status) == (0 if success else 1), output
        if success:
            assert re.search(rb"(?:^|\r?\n)0\r?\n", output), output
    finally:
        os.close(fd)
        if status is None:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
    print("PASS doas password accepted" if success else "PASS doas wrong password rejected", flush=True)


def check_generation(name, tools):
    wrapper = Path(DOAS)
    info = wrapper.stat()
    assert info.st_uid == 0 and info.st_mode & stat.S_ISUID
    assert not info.st_mode & (stat.S_IWGRP | stat.S_IWOTH)
    config = Path("/etc/doas.conf")
    assert config.stat().st_uid == 0
    assert stat.S_IMODE(config.stat().st_mode) == 0o440
    run(DOAS, "-C", config)
    assert not Path("/run/wrappers/bin/sudo").exists()
    assert user("bestie", DOAS, "-n", "-u", "daemon", tools / "id", "-u") == str(pwd.getpwnam("daemon").pw_uid)
    user("bestie", DOAS, "-n", tools / "id", "-u", exit_code=1)
    user("doas-test", DOAS, "-n", tools / "id", "-u", exit_code=1)
    assert user("bestie", DOAS, "-n", tools / "echo", name) == name
    user("bestie", DOAS, "-n", tools / "echo", "b" if name == "a" else "a", exit_code=1)
    user("bestie", DOAS, "-n", tools / "echo", name, "extra", exit_code=1)
    environment = user("bestie", "env", "DOAS_TEST_UNTRUSTED=poison", DOAS, "-n", "-u", "daemon", tools / "env")
    values = dict(line.split("=", 1) for line in environment.splitlines() if "=" in line)
    assert "DOAS_TEST_UNTRUSTED" not in values
    assert values["USER"] == "daemon" and values["DOAS_USER"] == "bestie"
    assert values["HOME"] == pwd.getpwnam("daemon").pw_dir
    assert "wheel" not in [g.gr_name for g in grp.getgrall() if "doas-test" in g.gr_mem]
    print("PASS doas generation " + name, flush=True)


def live(systems, tools):
    check_generation("a", tools)
    authenticate("incorrect-test-password", False, tools)
    authenticate("toor", True, tools)
    before = Path("/etc/doas.conf").read_bytes()
    systems.dry_activate()
    assert Path("/etc/doas.conf").read_bytes() == before
    for failure in ["invalid", "failed-activation"]:
        systems.failed_switch(failure)
        check_generation("a", tools)
    systems.restore_boot()
    systems.test("without-doas")
    assert not Path(DOAS).exists()
    systems.test("a")
    check_generation("a", tools)
    systems.test("nopass-wheel")
    assert user("bestie", DOAS, "-n", tools / "id", "-u") == "0"
    systems.test("a")
    check_generation("a", tools)
    systems.test("b")
    check_generation("b", tools)
    systems.test("a")
    check_generation("a", tools)
    systems.switch_and_rollback()
    check_generation("a", tools)


if __name__ == "__main__":
    check_service("doas", live, check_generation, tools=True)
