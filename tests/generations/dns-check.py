"""Check native DNS updates against a local test server; DNSSEC is not exercised."""

import collections
import socket
import socketserver
import struct
import subprocess
import sys
import threading
import time
from functools import partial
from pathlib import Path

from service_checks import check_service, eventually, process, run


def wire_name(name):
    return b"".join(bytes([len(part)]) + part.encode() for part in name.split(".") if part) + b"\0"


def question(packet):
    offset, labels = 12, []
    while packet[offset]:
        length = packet[offset]
        labels.append(packet[offset + 1 : offset + 1 + length].decode().lower())
        offset += length + 1
    offset += 1
    kind, family = struct.unpack_from("!HH", packet, offset)
    assert family == 1
    return ".".join(labels), kind, offset + 4


class TestDNS:
    def __init__(self):
        self.queries = collections.Counter()

    def answer(self, packet):
        name, kind, end = question(packet)
        self.queries[name, kind] += 1
        answers, authority, additional, rcode = [], [], [], 0

        def rr(owner, kind, data):
            return owner + struct.pack("!HHIH", kind, 1, 300, len(data)) + data

        if kind == 1 and name.endswith(".dns.example.com"):
            address = (
                "192.0.2.10"
                if name.endswith(".a.dns.example.com")
                else "192.0.2.20"
                if name.endswith(".b.dns.example.com")
                else "192.0.2.99"
            )
            answers.append(rr(b"\xc0\x0c", 1, socket.inet_aton(address)))
        elif kind == 2:
            answers.append(rr(b"\xc0\x0c", 2, wire_name("ns.dns.example.com")))
            additional.append(rr(wire_name("ns.dns.example.com"), 1, socket.inet_aton("127.0.0.1")))
        else:
            rcode = 3 if kind == 1 else 0
            soa = wire_name("ns.dns.example.com") + wire_name("hostmaster.dns.example.com")
            soa += struct.pack("!IIIII", 1, 300, 300, 300, 300)
            authority.append(rr(b"\0", 6, soa))
        header = struct.pack(
            "!HHHHHH",
            struct.unpack_from("!H", packet)[0],
            0x8580 | rcode,
            1,
            len(answers),
            len(authority),
            len(additional),
        )
        return header + packet[12:end] + b"".join(answers + authority + additional)

    def udp_server(self, address, port):
        responder = self

        class UDP(socketserver.BaseRequestHandler):
            def handle(self):
                packet, sock = self.request
                sock.sendto(responder.answer(packet), self.client_address)

        class Server(socketserver.UDPServer):
            address_family = socket.AF_INET6 if ":" in address else socket.AF_INET

        return Server((address, port), UDP)

    def __enter__(self):
        responder = self

        class TCP(socketserver.BaseRequestHandler):
            def handle(self):
                def receive(size):
                    packet = b""
                    while len(packet) < size:
                        chunk = self.request.recv(size - len(packet))
                        if not chunk:
                            raise EOFError("Incomplete DNS request")
                        packet += chunk
                    return packet

                self.request.settimeout(2)
                size = struct.unpack("!H", receive(2))[0]
                packet = receive(size)
                answer = responder.answer(packet)
                self.request.sendall(struct.pack("!H", len(answer)) + answer)

        class TCPServer(socketserver.TCPServer):
            allow_reuse_address = True

        self.servers = [self.udp_server("127.0.0.1", 15353), TCPServer(("127.0.0.1", 15353), TCP)]
        for server in self.servers:
            threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        return self

    def __exit__(self, *_):
        for server in self.servers:
            server.shutdown()
            server.server_close()


def query(name):
    packet = struct.pack("!HHHHHH", 1234, 0x0100, 1, 0, 0, 0) + wire_name(name)
    packet += struct.pack("!HH", 1, 1)
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.settimeout(2)
        sock.connect(("127.0.0.1", 53))
        sock.send(packet)
        answer = sock.recv(65535)
    assert answer[:2] == packet[:2]
    return struct.unpack_from("!H", answer, 2)[0] & 15


def stopped(name):
    run("/etc/rc.d/" + name, "check", exit_code=1)
    rows = subprocess.check_output(["ps", "-ax", "-o", "comm="], text=True)
    assert name not in rows.split()


def lookup(name):
    # Each invocation uses a new libc resolver context, as a new application would.
    result = subprocess.run(
        [
            sys.executable,
            "-B",
            "-c",
            "import socket,sys; print(socket.gethostbyname(sys.argv[1]))",
            name,
        ],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    assert result.returncode == 0, (name, result.stderr)
    return result.stdout.strip()


def check_generation(name):
    for service in ["resolvd", "unwind"]:
        run("/etc/rc.d/" + service, "check")
        process(service)

    def check():
        content = Path("/etc/resolv.conf").read_text()
        assert "search " + name + ".dns.example.com" in content, content
        assert not Path("/etc/resolv.conf").is_symlink()
        assert Path("/etc/resolv.conf").stat().st_mode & 0o777 == 0o644
        first = next(line for line in content.splitlines() if line.startswith("nameserver"))
        assert first.split("#", 1)[0].split() == ["nameserver", "127.0.0.1"], content
        assert query("blocked-" + name + ".dns.example.com") == 5
        address = "192.0.2.10" if name == "a" else "192.0.2.20"
        hostname = "fresh-" + str(time.monotonic_ns())
        actual = lookup(hostname)
        assert actual == address, (hostname, actual, content)

    eventually(check, retry=(AssertionError, OSError, subprocess.SubprocessError))


def live(systems, server):
    check_generation("a")
    pids = {name: process(name) for name in ["resolvd", "unwind"]}
    systems.dry_activate()
    systems.test("a")
    assert pids == {name: process(name) for name in pids}

    # A copy failure must leave the running resolver file intact.
    source = Path("/etc/resolv.conf.resolvd")
    original = source.readlink()
    content = Path("/etc/resolv.conf").read_bytes()
    source.unlink()
    source.symlink_to("/no-such-resolver-configuration")
    try:
        run("/etc/rc.d/resolvd", "reload", exit_code=1)
        assert Path("/etc/resolv.conf").read_bytes() == content
    finally:
        source.unlink()
        source.symlink_to(original)
    assert not list(Path("/etc").glob(".resolv.conf.*"))

    for failure in ["invalid", "failed-activation", "failed-resolvd-start", "failed-unwind-start"]:
        before = {name: process(name) for name in pids}
        systems.failed_switch(failure)
        check_generation("a")
        if failure == "invalid":
            assert before == {name: process(name) for name in pids}

    for name in ["resolvd", "unwind"]:
        before = {name: process(name) for name in pids}
        Path("/run/dns-fail-" + name + "-reload").touch()
        systems.failed_switch("b")
        check_generation("a")
        assert before == {name: process(name) for name in pids}
    systems.restore_boot()

    pids = {name: process(name) for name in pids}
    assert lookup("cached.dns.example.com") == "192.0.2.99"
    requests = server.queries["cached.dns.example.com", 1]
    systems.test("b")
    check_generation("b")
    assert query("blocked-a.dns.example.com") == 0
    assert pids == {name: process(name) for name in pids}
    assert lookup("cached.dns.example.com") == "192.0.2.99"
    assert server.queries["cached.dns.example.com", 1] == requests
    systems.test("b")
    assert pids == {name: process(name) for name in pids}

    for name in ["resolvd", "unwind"]:
        run("/etc/rc.d/" + name, "stop")
        eventually(partial(stopped, name), retry=(AssertionError, OSError, subprocess.SubprocessError))
    systems.test("a")
    for name in pids:
        stopped(name)
    for name in ["unwind", "resolvd"]:
        run("/etc/rc.d/" + name, "start")
    check_generation("a")
    systems.switch_and_rollback(check_generation)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--serve"]:
        # Bind both advertised addresses so replies use the queried source.
        responder = TestDNS()
        for address in sys.argv[2:]:
            server = responder.udp_server(address, 53)
            threading.Thread(target=server.serve_forever, daemon=True).start()
        print("DNS_READY", flush=True)
        threading.Event().wait()
    else:
        with TestDNS() as server:
            check_service("dns", partial(live, server=server), check_generation)
