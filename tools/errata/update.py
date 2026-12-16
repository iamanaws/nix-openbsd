"""Update an OpenBSD release’s source errata registry."""

import argparse
import base64
import fcntl
import hashlib
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

OPENBSD = Path(__file__).resolve().parents[2] / "pkgs/openbsd"
REGISTRIES = OPENBSD / "errata"
KERNEL_BUILD = "sys/arch/`machine`/compile/$KK"


def assignments(message, targets):
    instructions, _, diff = message.partition("\nIndex: ")
    _, apply, rebuild = instructions.partition("(cd /usr/src && patch -p0)")
    if not apply or not diff:
        return {}
    paths = set(re.findall(r"^Index: (.+)$", "Index: " + diff, re.MULTILINE))
    if not paths or any(not re.fullmatch(r"[\w.+/-]+", p) or ".." in p.split("/") for p in paths):
        return {}
    directories = set()
    for line in rebuild.splitlines():
        command = line.strip()
        if not command or command in {
            "make",
            "make obj",
            "make config",
            "make install",
            "KK=`sysctl -n kern.osversion | cut -d# -f1`",
        }:
            continue
        match = re.fullmatch(r"cd /usr/src/(\S+)", command)
        if match:
            directories.add(match[1])
        elif directories or line[0].isspace() or command.startswith(("cd ", "make ")):
            # Defer unfamiliar build steps rather than missing another consumer.
            return {}
    if KERNEL_BUILD in directories:
        directories.remove(KERNEL_BUILD)
        directories.add("sys")
    if not directories or not directories <= targets.keys():
        return {}
    owners, covered = {}, set()
    for directory in directories:
        files = {path for path in paths if path.startswith(directory + "/")}
        # Empty means relink only. Overlapping directories have ambiguous ownership.
        if not files or covered & files:
            return {}
        covered.update(files)
        names = targets[directory]
        if isinstance(names, str):
            names = [names]
        if not isinstance(names, list) or not names or not all(isinstance(n, str) and n for n in names):
            raise ValueError(f"expected package names for {directory}")
        for name in names:
            owners.setdefault(name, set()).update(files)
    if covered != paths:
        return {}
    return {name: sorted(files) if files != paths else [] for name, files in owners.items()}


def collect(archive, work, targets, release, key):
    packages, pending, numbers = {}, {}, set()
    for entry in archive:
        if entry.isdir():
            continue
        match = re.fullmatch(re.escape(release) + r"/([\w-]+)/(\d{3}_[a-zA-Z0-9_-]+)\.patch\.sig", entry.name)
        if not match or not entry.isfile():
            raise ValueError(f"unexpected archive entry: {entry.name}")
        arch, name = match.groups()
        signed = archive.extractfile(entry).read()
        file = work / (name + ".patch.sig")
        file.write_bytes(signed)
        verified = subprocess.check_output(["signify", "-Vep", key, "-x", file, "-m", "-"])
        message = verified.decode("utf-8", errors="surrogateescape")
        number = name.split("_", 1)[0]
        if (
            not re.search(rf"^OpenBSD {re.escape(release)} errata {number}\b", message, re.MULTILINE)
            or not re.search(rf"-x\s+{re.escape(file.name)}\s", message)
            or (arch, number) in numbers
        ):
            raise ValueError(f"unexpected or duplicate erratum: {entry.name}")
        numbers.add((arch, number))
        digest = "sha256-" + base64.b64encode(hashlib.sha256(signed).digest()).decode()
        path = f"{arch}/{name}"
        owners = assignments(message, targets)
        if not owners:
            pending[path] = digest
        for owner, files in owners.items():
            packages.setdefault(owner, {})[path] = {"hash": digest, "files": files} if files else digest
    if not numbers:
        raise ValueError("empty errata archive")
    return {"release": release, "targets": targets, "packages": packages, "unassigned": pending}


def hashes(registry):
    return {
        key: value["hash"] if isinstance(value, dict) else value
        for group in [registry["unassigned"], *registry["packages"].values()]
        for key, value in group.items()
    }


def update(archive, work, output, baseline, key):
    # A concurrent refresh must compare against the last complete registry.
    directory = os.open(output.parent, os.O_RDONLY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX)
        old = json.loads(output.read_bytes()) if output.exists() else baseline
        with tarfile.open(archive, "r:gz") as tar:
            result = collect(tar, work, baseline["targets"] | old["targets"], baseline["release"], key)
        for previous in (baseline, old):
            if previous["release"] != baseline["release"] or not hashes(previous).items() <= hashes(result).items():
                raise ValueError("release mismatch or previously recorded patch missing or changed")
        # A reviewed assignment may include relink-only consumers that the
        # source directory map cannot infer. The signed hashes match above.
        for path in list(result["unassigned"]):
            for previous in (baseline, old):
                owners = {name: entries[path] for name, entries in previous["packages"].items() if path in entries}
                if owners:
                    for name, entry in owners.items():
                        result["packages"].setdefault(name, {})[path] = entry
                    del result["unassigned"][path]
                    break
                entry = previous["unassigned"].get(path)
                if isinstance(entry, dict):
                    result["unassigned"][path] = entry
        data = json.dumps(result, indent=2, sort_keys=True) + "\n"
        if not output.exists() or output.read_text() != data:
            with tempfile.TemporaryDirectory(dir=output.parent) as staging:
                new = Path(staging) / "errata.json"
                new.write_text(data)
                if output.exists():
                    new.chmod(output.stat().st_mode & 0o777)
                new.replace(output)
        return result
    finally:
        os.close(directory)


def refresh(source, output):
    baseline = json.loads(source.read_bytes())
    release = baseline["release"]
    key = Path(__file__).with_name(f"openbsd-{release.replace('.', '')}-base.pub")
    url = f"https://cdn.openbsd.org/pub/OpenBSD/patches/{release}.tar.gz"
    with tempfile.TemporaryDirectory() as directory:
        work = Path(directory)
        archive = work / "patches.tar.gz"
        subprocess.run(
            [
                "curl",
                "--fail",
                "--silent",
                "--show-error",
                "--location",
                "--retry",
                "3",
                "--max-time",
                "120",
                "--output",
                archive,
                url,
            ],
            check=True,
        )
        result = update(archive, work, output, baseline, key)
    for name, patches in sorted(result["packages"].items()):
        print(f"{release} {name}: {len(patches)}")
    if result["unassigned"]:
        print("Unassigned patches: " + ", ".join(sorted(result["unassigned"])), file=sys.stderr)


def selections(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    pins = json.loads((OPENBSD / "releases.json").read_bytes())
    releases = sorted(pins["releases"])
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--release", choices=releases, help="refresh this release only")
    group.add_argument("--all", action="store_true", help="refresh all maintained releases (default)")
    parser.add_argument("output", type=Path, nargs="?", help="destination registry JSON")
    args = parser.parse_args(argv)
    if args.output:
        if args.all:
            parser.error("--all writes a separate registry for each release")
        release = args.release or pins["default"]
        if args.output.exists():
            release = json.loads(args.output.read_bytes())["release"]
            if release not in releases or (args.release and args.release != release):
                parser.error(f"{args.output} contains an incompatible release: {release}")
        releases = [release]
    elif args.release:
        releases = [args.release]
    for release in releases:
        source = REGISTRIES / f"{release}.json"
        if json.loads(source.read_bytes())["release"] != release:
            raise ValueError(f"{source.name} must contain release {release}")
        yield source, args.output or Path("pkgs/openbsd/errata") / source.name


def main():
    for source, output in selections(sys.argv[1:]):
        refresh(source, output)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, tarfile.TarError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
