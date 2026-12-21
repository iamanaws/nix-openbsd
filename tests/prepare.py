"""Build native test inputs in OpenBSD and import their closures into the host."""

import argparse
import json
import os
import re
import shlex
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path

from guest import FETCH, SOURCE, Guest, PayloadHandler, clone_state, serve_payload

STORE_PATH = re.compile(r"/nix/store/[a-z0-9]{32}-[a-zA-Z0-9+._?=-]+")


def root_paths(directory, paths):
    if paths:
        subprocess.run(
            ["nix-store", "--realise", "--indirect", "--add-root", directory / ".gc-root", "--stdin"],
            input="".join(f"{path}\n" for path in paths),
            text=True,
            stdout=subprocess.DEVNULL,
            check=True,
        )


@contextmanager
def transfer(work, paths, *, export=False, targets=None):
    """Stream inputs to the VM and retain only the requested output roots."""
    roots = []
    archive = work / "outputs.nar"
    received = False
    manifest = "".join(f"{path}\n" for path in paths).encode()

    class Handler(PayloadHandler):
        def do_GET(self):
            if self.path == self.prefix + "/paths":
                self.reply(manifest)
                return
            super().do_GET()

        def do_POST(self):
            if self.path == self.prefix + "/source.nar":
                size = int(self.headers.get("Content-Length", "-1"))
                if not 0 <= size <= len(manifest):
                    self.send_error(400)
                    return
                requested = self.rfile.read(size).decode(errors="replace").splitlines()
                if not set(requested).issubset(paths):
                    self.send_error(400)
                    return
                self.send_archive(requested)
                return
            if not export or self.path != self.prefix + "/missing":
                self.send_error(404)
                return
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 16 * 1024 * 1024:
                self.send_error(400)
                return
            body = self.rfile.read(size)
            requested, _, closure = body.partition(b"\n\n")
            outputs = requested.decode().splitlines()
            requisites = set(closure.decode().splitlines())
            if (
                len(body) != size
                or not outputs
                or not set(outputs).issubset(requisites)
                or not all(STORE_PATH.fullmatch(p) and not p.endswith(".drv") for p in requisites)
                or (targets and not set(targets.values()).issubset(outputs))
            ):
                self.send_error(400)
                return
            missing = subprocess.check_output(
                ["nix-store", "--check-validity", "--print-invalid", "--stdin"], input=closure
            )
            # Import can trigger automatic GC. Keep paths the guest omits until the outputs are rooted.
            root_paths(Path(temporary), requisites.difference(missing.decode().splitlines()))
            roots[:] = outputs
            self.reply(missing)

        def do_PUT(self):
            nonlocal received
            if not export or self.path != self.prefix + "/outputs.nar":
                self.send_error(404)
                return
            remaining = int(self.headers.get("Content-Length", "-1"))
            if not roots or remaining <= 0:
                self.send_error(400)
                return
            partial = archive.with_suffix(".partial")
            with partial.open("wb") as stream:
                while remaining:
                    chunk = self.rfile.read(min(remaining, 1024 * 1024))
                    if not chunk:
                        raise ConnectionError("Incomplete native test output export")
                    stream.write(chunk)
                    remaining -= len(chunk)
            partial.replace(archive)
            received = True
            self.reply(b"")

    with tempfile.TemporaryDirectory(dir=work) as temporary:
        with serve_payload(work / "public" if targets else None, paths, Handler) as url:
            yield url
        if not export:
            return
        if not received:
            raise RuntimeError("Guest did not export native outputs")
        with archive.open("rb") as stream, (work / "imported-paths").open("w") as imported:
            subprocess.run(["nix-store", "--import"], stdin=stream, stdout=imported, check=True)
        directory = work / ("roots" if targets else "outputs")
        directory.mkdir(exist_ok=True)
        root_paths(directory, roots)
    if targets:
        for name, path in targets.items():
            (directory / name).symlink_to(path)
    archive.unlink()


def prepare(source, launcher, work, targets, timeout, vm_state=None, allow_toolchain=False, selection=None):
    work.mkdir(parents=True, exist_ok=False)
    state = work / "state"
    if vm_state:
        clone_state(vm_state, state)
    with transfer(work, [source], export=True, targets=targets) as url:
        checks = (selection or {}).get("packages", [])
        # The packages check also exercises a real terminal outside its build.
        tmux = ""
        if "packages" in targets and (not checks or "packages" in checks):
            tmux = targets["packages"] + "/packages/test-tmux"
        settings = {
            "url": url,
            "source": source,
            "expected": json.dumps(targets),
            "selection": json.dumps(selection or {}),
            "cores": os.environ.get("NIX_VM_CORES", "2"),
            "allow_toolchain": int(allow_toolchain),
            "need_hosts": int("go" in targets or "packages" in targets),
            "base": targets.get("base", ""),
            "tmux": tmux,
        }
        (work / "public").mkdir()
        with (work / "public/build.sh").open("w") as script:
            for name, value in settings.items():
                print(f"{name}={shlex.quote(str(value))}", file=script)
            script.write(Path(__file__).with_suffix(".sh").read_text())
        with Guest(launcher, state, work / "console.log") as guest:
            guest.run(f"{FETCH} {url}/build.sh -o /tmp/build-tests.sh && bash /tmp/build-tests.sh", timeout)
    (work / "results.json").write_text(json.dumps(targets, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--launcher", required=True, type=Path)
    parser.add_argument("--work-dir", required=True, type=Path)
    parser.add_argument("--targets", required=True, type=Path)
    parser.add_argument("--selection", type=json.loads)
    parser.add_argument("--timeout", type=int, default=3600)
    parser.add_argument("--vm-state", type=Path)
    parser.add_argument("--allow-toolchain", action="store_true")
    args = parser.parse_args()
    targets = json.loads(args.targets.read_text())
    if not targets or not all(
        re.fullmatch(r"[a-z0-9-]+", name) and STORE_PATH.fullmatch(p) for name, p in targets.items()
    ):
        parser.error("expected non-empty native target store paths")
    prepare(
        SOURCE,
        args.launcher,
        args.work_dir,
        targets,
        args.timeout,
        args.vm_state,
        args.allow_toolchain,
        args.selection,
    )


if __name__ == "__main__":
    main()
