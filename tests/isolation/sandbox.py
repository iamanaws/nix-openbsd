"""Daemon and network fixtures for disposable OpenBSD guests."""

import json
import os
import resource
import secrets
import shlex
import shutil
import socket
import subprocess
import sys
import time
from contextlib import ExitStack, contextmanager
from pathlib import Path

DOMAINS = (201, 202, 203, 204)
DOMAIN_LIST = " ".join(map(str, DOMAINS))
SYSTEM_SOCKET = "/nix/var/nix/daemon-socket/socket"


def executable(name):
    path = shutil.which(name)
    if path is None:
        raise FileNotFoundError(name)
    return Path(path).resolve()


def client_env(work=None):
    return os.environ | {
        "NIX_REMOTE": "daemon",
        "NIX_DAEMON_SOCKET_PATH": str(work / "socket") if work else SYSTEM_SOCKET,
    }


def build_command(nix_build, fixtures, *, cores, kind="checks", **arguments):
    inputs = fixtures if kind in ("consumers", "exec-policies") else (fixtures / "builder").resolve(strict=True)
    argv = [str(nix_build), str(fixtures / "tests/build.nix")]
    for key, value in dict(fixtures=inputs, nonce=secrets.token_hex(8), kind=kind, **arguments).items():
        argv.extend(["--argstr", key, str(value)])
    return [*argv, "--no-out-link", "--no-substitute", "--max-jobs", "2", "--cores", str(cores)]


def as_user(argv, env):
    return [
        "su",
        "-l",
        "bestie",
        "-c",
        shlex.join(
            [
                "env",
                "NIX_REMOTE=daemon",
                "NIX_DAEMON_SOCKET_PATH=" + env["NIX_DAEMON_SOCKET_PATH"],
                *map(str, argv),
            ]
        ),
    ]


@contextmanager
def listeners():
    with ExitStack() as stack:
        ports = []
        for family, address in [(socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::1")]:
            listener = stack.enter_context(socket.socket(family, socket.SOCK_STREAM))
            listener.bind((address, 0))
            listener.listen(16)
            ports.append(listener.getsockname()[1])
        yield json.dumps(ports)


def clean_domains(fixtures):
    # A disconnected client can exit before its daemon worker cleans up.
    deadline = time.monotonic() + 30
    while True:
        remaining = [
            domain
            for domain in DOMAINS
            if subprocess.run(
                [fixtures / "ifconfig/bin/ifconfig", f"lo{domain}"],
                capture_output=True,
                timeout=30,
                check=False,
            ).returncode
            == 0
        ]
        if not remaining:
            return
        assert time.monotonic() < deadline, remaining
        time.sleep(0.1)


@contextmanager
def stopped_system_daemon():
    subprocess.run(["/etc/rc.d/nix_daemon", "stop"], check=True)
    try:
        yield
    finally:
        subprocess.run(["/etc/rc.d/nix_daemon", "start"], check=True)


def sandbox_options(cores, domains=DOMAIN_LIST):
    return [
        "--option",
        "sandbox",
        "true",
        "--option",
        "sandbox-fallback",
        "false",
        "--option",
        "sandbox-rdomains",
        domains,
        "--option",
        "trusted-users",
        "root",
        "--option",
        "max-jobs",
        "2",
        "--option",
        "cores",
        str(cores),
    ]


@contextmanager
def private_daemon(binary, env, log, options=(), *, limits=None):
    path = Path(env["NIX_DAEMON_SOCKET_PATH"])
    assert path == log.parent / "socket"
    path.unlink(missing_ok=True)
    argv = [binary, *options]
    if limits:
        # Set hard limits in a fresh process. The parent runs HTTP server threads.
        argv = [sys.executable, "-B", __file__, json.dumps(limits), *argv]
    with log.open("w") as stream:
        daemon = subprocess.Popen(
            argv, env=env | {"NIX_REMOTE": "local"}, stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT
        )
        try:
            for _ in range(100):
                assert daemon.poll() is None, f"Daemon exited during startup, see {log}"
                if path.is_socket():
                    yield daemon
                    return
                time.sleep(0.1)
            raise AssertionError(f"Daemon did not create its socket, see {log}")
        finally:
            daemon.terminate()
            try:
                daemon.wait(timeout=30)
            except subprocess.TimeoutExpired:
                daemon.kill()
                daemon.wait()
                raise


@contextmanager
def pf_disabled(binary):
    def command(*args):
        return subprocess.run([str(binary), *map(str, args)], capture_output=True, text=True, timeout=30, check=True)

    def enabled():
        return "Status: Enabled" in command("-si").stdout

    original = enabled()
    try:
        if original:
            command("-d")
        assert not enabled()
        yield command
    finally:
        if enabled() != original:
            command("-e" if original else "-d")


if __name__ == "__main__":
    for number, value in json.loads(sys.argv[1]).items():
        resource.setrlimit(int(number), tuple(value))
    os.execv(sys.argv[2], sys.argv[2:])
