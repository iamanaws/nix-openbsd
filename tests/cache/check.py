"""Check native, cross-built and bootstrap cache availability.

Run with Python 3 and Nix on PATH. This checks narinfo availability, not NAR
downloads or signatures; the fresh VM test exercises actual substitution.
"""

import argparse
import json
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[2]
CACHES = ("https://nix-openbsd.cachix.org", "https://cache.nixos.org")


def check_retention(bundle, revision):
    with tempfile.NamedTemporaryFile() as graph:
        subprocess.run(
            [
                "nix",
                "derivation",
                "show",
                "--accept-flake-config",
                "--recursive",
                revision + "#packages.x86_64-openbsd.native-system",
            ],
            stdout=graph,
            check=True,
        )
        manifest = json.loads(
            subprocess.check_output(
                [
                    "nix",
                    "eval",
                    "--impure",
                    "--accept-flake-config",
                    "--json",
                    "-f",
                    ROOT / "tools/cache-bundle.nix",
                    "--argstr",
                    "flakeRef",
                    revision,
                    "--argstr",
                    "graphFile",
                    graph.name,
                    "manifest",
                ]
            )
        )
    for name, expected in manifest["members"].items():
        if (bundle / name).resolve() != Path(expected):
            raise ValueError(f"Release bundle is missing {name}: {expected}")
    retained = subprocess.check_output(["nix-store", "-qR", bundle / "packages"], text=True).splitlines()
    missing = set(manifest["packageRoots"]).difference(retained)
    if missing:
        raise ValueError("Missing package roots:\n" + "\n".join(sorted(missing)))


def locate(path):
    for cache in CACHES:
        url = cache + "/" + path.removeprefix("/nix/store/").split("-")[0] + ".narinfo"
        try:
            with urlopen(Request(url, headers={"User-Agent": "nix-openbsd-cache-check/1.0"}), timeout=30) as response:
                fields = dict(line.split(": ", 1) for line in response.read().decode().splitlines() if ": " in line)
        except HTTPError as error:
            if error.code == 404:
                continue
            raise
        if fields.get("StorePath") != path:
            raise ValueError("Unexpected StorePath in " + url)
        return cache, ["/nix/store/" + ref for ref in fields.get("References", "").split()]
    return None, []


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("flake", help="prefer a published, revision-pinned flake reference")
    parser.add_argument("--report", help="write the full JSON availability report")
    parser.add_argument("--release-bundle", type=Path, help="check the full inventory against a built release bundle")
    parser.add_argument(
        "--bootstrap", action="store_true", help="also check the cross-built seed outputs used to bootstrap stdenv"
    )
    parser.add_argument(
        "--cross", action="store_true", help="also check the selected cross-built packages and stock release media"
    )
    parser.add_argument("--local", action="store_true", help="check bundle retention before publication")
    args = parser.parse_args()
    if args.local and not args.release_bundle:
        parser.error("--local requires --release-bundle")
    revision = json.loads(
        subprocess.check_output(
            [
                "nix",
                "flake",
                "metadata",
                "--accept-flake-config",
                "--json",
                args.flake,
            ]
        )
    )["url"]
    bundle = args.release_bundle.resolve(strict=True) if args.release_bundle else None
    if bundle:
        check_retention(bundle, revision)
        if args.local:
            return
    inventory = json.loads(
        subprocess.check_output(
            [
                "nix-instantiate",
                "--eval",
                "--strict",
                "--accept-flake-config",
                "--json",
                ROOT / "tools/cache-roots.nix",
                "--argstr",
                "flakeRef",
                revision,
                "--arg",
                "bootstrap",
                "true" if args.bootstrap or args.release_bundle else "false",
                "--arg",
                "cross",
                "true" if args.cross or args.release_bundle else "false",
            ]
        )
    )
    roots = inventory["roots"]
    bootstrap = inventory["bootstrap"]
    pending = set(roots.values()) | set(bootstrap.values())
    if bundle:
        pending.add(str(bundle))
    locations = {}
    with ThreadPoolExecutor(max_workers=8) as pool:
        while pending:
            batch = sorted(pending)
            pending = set()
            for path, (cache, refs) in zip(batch, pool.map(locate, batch)):
                locations[path] = cache
                pending.update(refs)
            pending.difference_update(locations)
    missing = sorted(path for path, cache in locations.items() if cache is None)
    report = {"flake": args.flake, "roots": roots, "locations": locations, "missing": missing}
    if bootstrap:
        report["bootstrap"] = bootstrap
    if args.report:
        with open(args.report, "w") as stream:
            json.dump(report, stream, indent=2)
            stream.write("\n")
    for name, path in roots.items():
        print(f"{name}: {locations[path] or 'MISSING'} ({path})")
    if bootstrap:
        print(f"{len(set(bootstrap.values()))} bootstrap outputs checked")
    for cache in CACHES:
        print(f"{cache}: {sum(value == cache for value in locations.values())} paths")
    for path in missing:
        print("MISSING:", path)
    print(f"{len(locations)} paths checked; {len(missing)} missing")
    raise SystemExit(bool(missing))


if __name__ == "__main__":
    main()
