"""Guest helpers for checking OpenBSD services across generations."""

import argparse
import subprocess
import time
from pathlib import Path


def run(*args, input=None, exit_code=0, env=None, timeout=120):
    result = subprocess.run(
        list(map(str, args)), input=input, capture_output=True, text=True, env=env, timeout=timeout, check=False
    )
    print(result.stdout + result.stderr, end="", flush=True)
    assert result.returncode == exit_code, (args, result.returncode, exit_code)
    return result.stdout.strip()


def eventually(check, timeout=30, *, retry=(AssertionError, OSError)):
    deadline = time.monotonic() + timeout
    while True:
        try:
            return check()
        except retry:
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.2)


def process(name):
    rows = subprocess.check_output(["ps", "-ax", "-o", "pid=,ppid=,comm="], text=True)
    parents = [
        int(fields[0]) for line in rows.splitlines() if len(fields := line.split()) == 3 and fields[1:] == ["1", name]
    ]
    assert len(parents) == 1, (name, parents)
    return parents[0]


BOOT_DEFAULT = Path("/boot/nixos/default.conf")


def check_selection(running, profile, boot=None):
    current = Path("/run/current-system").resolve()
    selected = Path("/nix/var/nix/profiles/system").resolve()
    assert current == running, (current, running)
    assert selected == profile, (selected, profile)
    if boot is not None:
        assert BOOT_DEFAULT.read_bytes() == boot


class Generations:
    """Live changes start on A and must leave A selected for the next boot."""

    def __init__(self, fixtures, timeout):
        self.fixtures = fixtures
        self.a = (fixtures / "a").resolve(strict=True)
        self.b = (fixtures / "b").resolve(strict=True)
        self.timeout = timeout
        self.boot = BOOT_DEFAULT.read_bytes()
        check_selection(self.a, self.a)

    def dry_activate(self):
        run("nixos-rebuild", "dry-activate", "--store-path", self.b, timeout=self.timeout)
        check_selection(self.a, self.a, self.boot)

    def failed_switch(self, name):
        candidate = (self.fixtures / name).resolve(strict=True)
        run("nixos-rebuild", "switch", "--store-path", candidate, exit_code=1, timeout=self.timeout)
        # Nix selects the candidate before activation. The running system and boot entry survive.
        check_selection(self.a, candidate, self.boot)

    def restore_boot(self):
        run("nixos-rebuild", "boot", "--store-path", self.a, timeout=self.timeout)
        check_selection(self.a, self.a, self.boot)

    def test(self, name):
        candidate = (self.fixtures / name).resolve(strict=True)
        run("nixos-rebuild", "test", "--store-path", candidate, timeout=self.timeout)
        check_selection(candidate, self.a, self.boot)

    def switch_and_rollback(self, check=None):
        run("nixos-rebuild", "switch", "--store-path", self.b, timeout=self.timeout)
        check_selection(self.b, self.b)
        if check:
            check("b")
        run("nixos-rebuild", "switch", "--rollback", timeout=self.timeout)
        check_selection(self.a, self.a)
        if check:
            check("a")


def check_service(name, live, check_generation, *, tools=False, timeout=120):
    parser = argparse.ArgumentParser()
    parser.add_argument("phase", choices=["live", "a", "b"])
    if tools:
        parser.add_argument("tools", type=Path)
    parser.add_argument("fixtures", nargs="?", type=Path)
    args = parser.parse_args()
    extra = [args.tools] if tools else []
    if args.phase == "live":
        if not args.fixtures:
            parser.error("live checks require the fixture bundle")
        live(Generations(args.fixtures, timeout), *extra)
    else:
        check_generation(args.phase, *extra)
    print(f"{name.upper()}_{args.phase.upper()}_PASS", flush=True)
