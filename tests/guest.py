"""Console access and private copies of prepared OpenBSD test disks."""

import argparse
import json
import os
import re
import secrets
import shutil
import signal
import socket
import subprocess
import tempfile
import threading
import time
from contextlib import ExitStack, contextmanager
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1]


def load_suites(runner=None):
    # The packaged runner and local checks receive the catalogue at build time.
    if path := os.environ.get("OPENBSD_TEST_SUITES"):
        manifest = Path(path).read_text()
    else:
        manifest = subprocess.check_output(
            [
                "nix",
                "eval",
                "--json",
                "--file",
                Path(__file__).with_name("suites.nix"),
                "manifest",
            ]
        )
    return {suite["name"]: suite for suite in json.loads(manifest) if runner is None or suite["runner"] == runner}


def read_result(log, marker, *required):
    lines = log.read_text(errors="replace").splitlines()
    for line in required:
        assert line in lines, f"Missing {line} in {log}"
    prefix = marker + "_RESULT "
    records = [line.removeprefix(prefix) for line in lines if line.startswith(prefix)]
    assert len(records) == 1, f"Expected one {marker} result in {log}, got {len(records)}"
    result = json.loads(records[0])
    assert result.get("result") == "passed", f"{marker} did not pass in {log}: {result}"
    return result


def closure(*paths):
    return set(
        subprocess.check_output(
            ["nix-store", "--query", "--requisites", *paths],
            text=True,
        ).splitlines()
    )


def export_paths(paths, stream):
    subprocess.run(
        ["nix-store", "--export", "--stdin"],
        stdout=stream,
        input="".join(f"{path}\n" for path in paths).encode(),
        check=True,
    )


# Login can precede the DHCP lease. Retry small files and readiness probes only.
FETCH = "curl --noproxy '*' --retry 60 --retry-all-errors --retry-delay 1 --connect-timeout 2 --max-time 5 -fsS"


class PayloadHandler(BaseHTTPRequestHandler):
    def __init__(self, *args, prefix, payload, paths):
        self.prefix = prefix
        self.payload = payload
        self.paths = paths
        super().__init__(*args)

    def do_HEAD(self):
        if self.path != self.prefix + "/source.nar" or self.paths is None:
            self.send_error(404)
            return
        self.send_response(200)
        self.end_headers()

    def do_GET(self):
        prefix = self.prefix + "/"
        if not self.path.startswith(prefix):
            self.send_error(404)
            return
        name = self.path.removeprefix(prefix)
        if name == "source.nar" and self.paths is not None:
            self.send_archive(self.paths)
            return
        if self.payload and Path(name).name == name:
            path = self.payload / name
            if path.is_file() and not path.is_symlink():
                self.reply(path.read_bytes())
                return
        self.send_error(404)

    def send_archive(self, paths):
        # HTTP/1.0 delimits the archive by EOF. No host copy is needed.
        self.send_response(200)
        self.end_headers()
        export_paths(paths, self.wfile)

    def reply(self, data):
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, format, *_):
        pass


@contextmanager
def serve_payload(payload, paths=None, handler=PayloadHandler):
    """Expose only this test's files and store paths through a private URL."""
    prefix = "/" + secrets.token_hex(24)
    request = partial(handler, prefix=prefix, payload=payload, paths=paths)
    with ThreadingHTTPServer(("127.0.0.1", 0), request) as server:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f"http://10.0.2.2:{server.server_port}{prefix}"
        finally:
            server.shutdown()
            thread.join()


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def cross_vm_env(work):
    """Paths used by the cross-built NixBSD launcher."""
    runtime = work / "runtime"
    runtime.mkdir(parents=True, exist_ok=True)
    return {
        "NIX_DISK_IMAGE": str(work / "disk.qcow2"),
        "NIX_EFI_VARS": str(work / "efi.fd"),
        "TMPDIR": str(runtime),
        "USE_TMPDIR": "1",
    }


def qmp(path, command, arguments):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(10)
        connection.connect(str(path))
        stream = connection.makefile("rwb", buffering=0)
        assert "QMP" in json.loads(stream.readline())
        for request in [{"execute": "qmp_capabilities"}, {"execute": command, "arguments": arguments}]:
            stream.write((json.dumps(request) + "\n").encode())
            while True:
                response = json.loads(stream.readline())
                if "error" in response:
                    raise RuntimeError(response["error"])
                if "return" in response:
                    break


def clone_state(source, destination):
    source, destination = Path(source).resolve(), Path(destination)
    for name in ["disk.qcow2", "efi.fd"]:
        if not (source / name).is_file():
            raise ValueError(f"Missing prepared VM file: {source / name}")
    destination.mkdir(parents=True, exist_ok=False)
    subprocess.run(
        [
            "qemu-img",
            "create",
            "-f",
            "qcow2",
            "-F",
            "qcow2",
            "-b",
            str(source / "disk.qcow2"),
            str(destination / "disk.qcow2"),
        ],
        check=True,
    )
    shutil.copyfile(source / "efi.fd", destination / "efi.fd")
    (destination / "efi.fd").chmod(0o600)


@contextmanager
def vm_workspace(name, keep):
    """Only clean up files created here. A supplied recovery disk belongs to the caller."""
    work = Path(tempfile.mkdtemp(prefix=f"nixopenbsd-{name}."))
    print(f"Test files: {work}", flush=True)
    (work / "public").mkdir()
    try:
        yield work
    finally:
        print(f"Logs: {work}", flush=True)
    if not keep:
        if (work / "state").exists():
            shutil.rmtree(work / "state")
        shutil.rmtree(work / "public")
        (work / "launcher").unlink(missing_ok=True)


@contextmanager
def private_disk(base, state, keep):
    clone_state(base, state)
    yield state
    # Retain failed disks for inspection.
    if not keep:
        shutil.rmtree(state)


@contextmanager
def install_guests(launcher, states, work):
    guests = {}
    with ExitStack() as stack:
        for role, state in states.items():
            guest = Guest(launcher, state, work / (role + "-install.log"), defer_login=True)
            guests[role] = stack.enter_context(guest)
        for guest in guests.values():
            guest.login()
        yield guests


def fixture_parser(description, runner):
    suites = load_suites(runner)
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument("suite", choices=suites)
    parser.add_argument("--launcher", required=True, type=Path)
    parser.add_argument("--fixtures", required=True, type=Path)
    if runner != "generation":
        parser.add_argument("--vm-state", required=True, type=Path)
    parser.add_argument("--timeout", type=int, default=3600)
    parser.add_argument("--keep", action="store_true")
    return parser, suites


class Guest:
    def __init__(
        self,
        launcher,
        state,
        log,
        timeout=600,
        extra_args=(),
        *,
        defer_login=False,
        deadline=None,
        http_port=0,
        ssh_port=0,
        env=None,
        echo=False,
        new_session=False,
    ):
        self.launcher, self.state, self.log = Path(launcher), Path(state), Path(log)
        self.timeout = timeout
        self.deadline = deadline
        self.extra_args = list(map(str, extra_args))
        self.defer_login = defer_login
        self.http_port, self.ssh_port = http_port, ssh_port
        self.env, self.echo = env or {}, echo
        self.new_session = new_session

    def __enter__(self):
        self.buffer = b""
        self.logged_in = False
        self.log.parent.mkdir(parents=True, exist_ok=True)
        with ExitStack() as files:
            self.writer = files.enter_context(self.log.open("wb", buffering=0))
            self.reader = files.enter_context(self.log.open("rb"))
            # By default QEMU allocates the host ports when it binds them.
            command = self.launcher
            if command.is_dir():
                command /= "bin/run-openbsd-native-vm"
            self.process = subprocess.Popen(
                [str(command), *self.extra_args],
                stdin=subprocess.PIPE,
                start_new_session=self.new_session,
                stdout=self.writer,
                stderr=subprocess.STDOUT,
                env=os.environ
                | self.env
                | {
                    "NIX_VM_STATE_DIR": str(self.state),
                    "NIX_VM_HTTP_PORT": str(self.http_port),
                    "NIX_VM_SSH_PORT": str(self.ssh_port),
                },
            )
            assert self.process.stdin is not None
            files.callback(self.process.stdin.close)
            self.files = files.pop_all()
        try:
            if not self.defer_login:
                self.login()
            return self
        except BaseException as error:
            self.__exit__(type(error), error, error.__traceback__)
            raise

    def login(self, user="root"):
        self.expect(rb"login:")
        self.send(user)
        self.expect(rb"Password:")
        self.send("toor")
        self.expect_prompt(user)
        self.send("stty -echo; PS1=''; PS2=''; printf '\\nTEST_GUEST_READY\\n'")
        self.expect(rb"\r?\nTEST_GUEST_READY\r?\n")
        self.logged_in = True

    def expect_prompt(self, user):
        prompt = rb"# " if user == "root" else rb"\$ "
        self.expect(re.escape(user.encode()) + rb"@|[\w.-]+" + prompt)

    def logout(self):
        self.send("exit")
        self.logged_in = False

    def expect(self, pattern, timeout=None, *, poll_interval=0.1):
        deadline = time.monotonic() + (timeout or self.timeout)
        if self.deadline is not None:
            deadline = min(deadline, self.deadline)
        while True:
            match = re.search(pattern, self.buffer)
            if match:
                self.buffer = self.buffer[match.end() :]
                return match
            # A compiler can be quiet for minutes. Search again only after new output.
            while time.monotonic() < deadline:
                data = self.reader.read()
                if data:
                    break
                if self.process.poll() is not None:
                    raise RuntimeError(f"VM exited; see {self.log}")
                time.sleep(poll_interval)
            else:
                raise TimeoutError(f"Waiting for {pattern!r}; see {self.log}")
            if self.echo:
                print(data.decode(errors="replace"), end="", flush=True)
            self.buffer = self.buffer[-1024 * 1024 :] + data

    def send(self, command):
        assert self.process.stdin is not None
        self.process.stdin.write((command + "\n").encode())
        self.process.stdin.flush()

    def run(self, command, timeout=None):
        marker = "TEST_COMMAND_" + secrets.token_hex(8)
        self.send(command + f"; printf '\\n{marker}:%s\\n' \"$?\"")
        code = int(self.expect(rb"\r?\n" + marker.encode() + rb":([0-9]+)\r?\n", timeout).group(1))
        if code:
            raise RuntimeError(f"Guest command failed ({code}); see {self.log}")

    def stop(self, sig):
        if self.new_session:
            os.killpg(self.process.pid, sig)
        else:
            self.process.send_signal(sig)

    def __exit__(self, error, *_):
        clean = self.process.poll() == 0
        try:
            if self.process.poll() is None:
                try:
                    if self.logged_in:
                        if error:
                            self.send("\x03")
                        self.send("shutdown -p now")
                    else:
                        self.stop(signal.SIGTERM)
                    self.process.wait(timeout=60)
                    clean = self.process.returncode == 0
                except BrokenPipeError, subprocess.TimeoutExpired:
                    self.stop(signal.SIGTERM)
                    try:
                        self.process.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        self.stop(signal.SIGKILL)
                        self.process.wait()
        finally:
            self.files.close()
        if error is None and not clean:
            raise RuntimeError(f"VM did not shut down cleanly; see {self.log}")
