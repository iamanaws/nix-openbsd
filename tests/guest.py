"""Console access and private copies of prepared OpenBSD test disks."""
import argparse
from contextlib import contextmanager, ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import signal
import socket
import subprocess
import tempfile
import threading
import time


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


def closure(*paths):
    return set(subprocess.check_output(
        ['nix-store', '--query', '--requisites', *paths], text=True,
    ).splitlines())


def export_paths(paths, stream):
    subprocess.run(['nix-store', '--export', '--stdin'], stdout=stream,
                   input=''.join(f'{path}\n' for path in paths).encode(), check=True)


# Login can precede the DHCP lease. Retry small files and readiness probes only.
FETCH = ("curl --noproxy '*' --retry 60 --retry-all-errors --retry-delay 1 "
         "--connect-timeout 2 --max-time 5 -fsS")


class PayloadHandler(BaseHTTPRequestHandler):
    def do_HEAD(self):
        if self.path != self.server.prefix + '/source.nar' or self.server.paths is None:
            self.send_error(404)
            return
        self.send_response(200)
        self.end_headers()

    def do_GET(self):
        prefix = self.server.prefix + '/'
        if not self.path.startswith(prefix):
            self.send_error(404)
            return
        name = self.path.removeprefix(prefix)
        if name == 'source.nar' and self.server.paths is not None:
            # HTTP/1.0 delimits the archive by EOF. No host copy is needed.
            self.send_response(200)
            self.end_headers()
            paths = self.server.paths
            export_paths(paths() if callable(paths) else paths, self.wfile)
            return
        if self.server.payload and Path(name).name == name:
            path = self.server.payload / name
            if path.is_file() and not path.is_symlink():
                self.reply(path.read_bytes())
                return
        self.send_error(404)

    def reply(self, data):
        self.send_response(200)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *_):
        pass


@contextmanager
def serve_payload(payload, paths=None, handler=PayloadHandler):
    """Expose only this test's files and store paths through a private URL."""
    with ThreadingHTTPServer(('127.0.0.1', 0), handler) as server:
        server.prefix = '/' + secrets.token_hex(24)
        server.payload = payload
        server.paths = paths
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            yield f'http://10.0.2.2:{server.server_port}{server.prefix}'
        finally:
            server.shutdown()
            thread.join()


def qmp(path, command, arguments):
    with socket.socket(socket.AF_UNIX) as connection:
        connection.settimeout(10)
        connection.connect(str(path))
        stream = connection.makefile('rwb', buffering=0)
        assert 'QMP' in json.loads(stream.readline())
        for request in [{'execute': 'qmp_capabilities'},
                        {'execute': command, 'arguments': arguments}]:
            stream.write((json.dumps(request) + '\n').encode())
            while True:
                response = json.loads(stream.readline())
                if 'error' in response:
                    raise RuntimeError(response['error'])
                if 'return' in response:
                    break


def clone_state(source, destination):
    source, destination = Path(source).resolve(), Path(destination)
    for name in ['disk.qcow2', 'efi.fd']:
        if not (source / name).is_file():
            raise ValueError(f'Missing prepared VM file: {source / name}')
    destination.mkdir(parents=True, exist_ok=False)
    subprocess.run(['qemu-img', 'create', '-f', 'qcow2', '-F', 'qcow2',
                    '-b', str(source / 'disk.qcow2'), str(destination / 'disk.qcow2')], check=True)
    shutil.copyfile(source / 'efi.fd', destination / 'efi.fd')
    (destination / 'efi.fd').chmod(0o600)


@contextmanager
def install_guests(launcher, base, states, work):
    guests = {}
    with ExitStack() as stack:
        for role, state in states.items():
            clone_state(base, state)
            guest = Guest(launcher, state, work / (role + '-install.log'), defer_login=True)
            guests[role] = stack.enter_context(guest)
        for guest in guests.values():
            guest.login()
        yield guests


def fixture_parser(description, *aliases):
    parser = argparse.ArgumentParser(description=description)
    parser.add_argument('--source', required=True, type=Path)
    parser.add_argument('--launcher', required=True, type=Path)
    parser.add_argument('--fixtures', *aliases, required=True, type=Path)
    parser.add_argument('--vm-state', required=True, type=Path)
    parser.add_argument('--timeout', type=int, default=3600)
    parser.add_argument('--keep', action='store_true')
    return parser


def run_sandbox(args, suite, extra=()):
    fixtures = args.fixtures.resolve(strict=True)
    work = Path(tempfile.mkdtemp(prefix=f'nixopenbsd-{suite}.'))
    print(f'{suite} tests: {work}', flush=True)
    state, log = work / 'state', work / 'console.log'
    clone_state(args.vm_state, state)
    command = [str(fixtures / 'python3/bin/python3'), '-B',
               str(fixtures / 'source/tests' / suite / 'proof.py'), str(fixtures), str(args.timeout), *extra]
    with Guest(args.launcher, state, log) as guest:
        guest.run(shlex.join(command), args.timeout)
    contents = log.read_text(errors='replace')
    marker = suite.upper().replace('-', '_')
    passed = marker + '_RUNTIME_PASS'
    match = re.search(rf'^{marker}_RESULT (.+)$', contents, re.M)
    assert passed in contents and match, f'Missing {marker} results in {log}'
    results = json.loads(match.group(1))
    assert results['result'] == 'passed', results
    (work / 'results.json').write_text(json.dumps(results, indent=2) + '\n')
    print(json.dumps(results), flush=True)
    print(passed, flush=True)
    if not args.keep:
        shutil.rmtree(state)


@contextmanager
def linked_guests(args, work, links):
    """Connect a server to a rebootable client over private QEMU NICs."""
    # Reserve distinct ports for all links before releasing them to the server.
    with ExitStack() as sockets:
        ports = []
        for _ in links:
            listener = sockets.enter_context(socket.socket())
            listener.bind(('127.0.0.1', 0))
            ports.append(listener.getsockname()[1])

    def boot(role, log=None):
        endpoint, suffix = ('listen', '01') if role == 'server' else ('connect', '02')
        flags = []
        for (network, device, mac), port in zip(links, ports):
            flags += ['-netdev', f'socket,id={network},{endpoint}=127.0.0.1:{port}',
                      '-device', f'virtio-net-pci,netdev={network},id={device},mac={mac}:{suffix}']
        if role == 'client':
            monitor.unlink(missing_ok=True)
            flags += ['-qmp', f'unix:{monitor},server=on,wait=off']
        return Guest(args.launcher, work / role, work / (log or f'{role}.log'), extra_args=flags)

    # Keep the QMP socket path short even with a long --work-dir.
    results = {}
    with tempfile.TemporaryDirectory(prefix='nixopenbsd-qmp.', dir='/tmp') as directory:
        monitor = Path(directory) / 'client.qmp'
        try:
            yield boot, monitor, results
        finally:
            (work / 'results.json').write_text(json.dumps(results, indent=2) + '\n')
    if not args.keep:
        for role in ('server', 'client'):
            shutil.rmtree(work / role)


class Guest:
    def __init__(self, launcher, state, log, timeout=600, extra_args=(), *,
                 defer_login=False, http_port=0, ssh_port=0, env=None, echo=False, new_session=False):
        self.launcher, self.state, self.log = Path(launcher), Path(state), Path(log)
        self.timeout = timeout
        self.extra_args = list(map(str, extra_args))
        self.defer_login = defer_login
        self.http_port, self.ssh_port = http_port, ssh_port
        self.env, self.echo = env or {}, echo
        self.new_session = new_session

    def __enter__(self):
        self.buffer = b''
        self.logged_in = False
        self.log.parent.mkdir(parents=True, exist_ok=True)
        with ExitStack() as files:
            self.writer = files.enter_context(self.log.open('wb', buffering=0))
            self.reader = files.enter_context(self.log.open('rb'))
            # By default QEMU allocates the host ports when it binds them.
            command = self.launcher
            if command.is_dir():
                command /= 'bin/run-openbsd-native-vm'
            self.process = subprocess.Popen(
                [str(command), *self.extra_args], stdin=subprocess.PIPE, start_new_session=self.new_session,
                stdout=self.writer, stderr=subprocess.STDOUT,
                env=os.environ | self.env | {'NIX_VM_STATE_DIR': str(self.state),
                                             'NIX_VM_HTTP_PORT': str(self.http_port),
                                             'NIX_VM_SSH_PORT': str(self.ssh_port)},
            )
            files.callback(self.process.stdin.close)
            self.files = files.pop_all()
        try:
            if not self.defer_login:
                self.login()
            return self
        except BaseException as error:
            self.__exit__(type(error), error, error.__traceback__)
            raise

    def login(self, user='root'):
        self.expect(rb'login:')
        self.send(user)
        self.expect(rb'Password:')
        self.send('toor')
        prompt = rb'# ' if user == 'root' else rb'\$ '
        self.expect(re.escape(user.encode()) + rb'@|[\w.-]+' + prompt)
        self.send("stty -echo; PS1=''; PS2=''; printf '\\nTEST_GUEST_READY\\n'")
        self.expect(rb'\r?\nTEST_GUEST_READY\r?\n')
        self.logged_in = True

    def logout(self):
        self.send('exit')
        self.logged_in = False

    def expect(self, pattern, timeout=None):
        deadline = time.monotonic() + (timeout or self.timeout)
        while True:
            match = re.search(pattern, self.buffer)
            if match:
                self.buffer = self.buffer[match.end():]
                return match
            # A compiler can be quiet for minutes. Search again only after new output.
            while time.monotonic() < deadline:
                data = self.reader.read()
                if data:
                    break
                if self.process.poll() is not None:
                    raise RuntimeError(f'VM exited; see {self.log}')
                time.sleep(.1)
            else:
                raise TimeoutError(f'Waiting for {pattern!r}; see {self.log}')
            if self.echo:
                print(data.decode(errors='replace'), end='', flush=True)
            self.buffer = self.buffer[-1024 * 1024:] + data

    def send(self, command):
        self.process.stdin.write((command + '\n').encode())
        self.process.stdin.flush()

    def run(self, command, timeout=None):
        marker = 'TEST_COMMAND_' + secrets.token_hex(8)
        self.send(command + f"; printf '\\n{marker}:%s\\n' \"$?\"")
        code = int(self.expect(rb'\r?\n' + marker.encode() + rb':([0-9]+)\r?\n', timeout).group(1))
        if code:
            raise RuntimeError(f'Guest command failed ({code}); see {self.log}')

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
                            self.send('\x03')
                        self.send('shutdown -p now')
                    else:
                        self.stop(signal.SIGTERM)
                    self.process.wait(timeout=60)
                    clean = self.process.returncode == 0
                except (BrokenPipeError, subprocess.TimeoutExpired):
                    self.stop(signal.SIGTERM)
                    try:
                        self.process.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        self.stop(signal.SIGKILL)
                        self.process.wait()
        finally:
            self.files.close()
        if error is None and not clean:
            raise RuntimeError(f'VM did not shut down cleanly; see {self.log}')
