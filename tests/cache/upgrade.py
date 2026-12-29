"""Test a published system rebuild in a fresh VM from an earlier release."""

import argparse
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
from contextlib import ExitStack
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from threading import Thread

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tests"))
from guest import Guest

CUSTOM_SYSTEM = """mk: (mk { modules = [{
  networking.hostName = "cache-check";
  users.users.root.hashedPasswordFile = "/var/db/root.hash";
  services.openssh.enable = true;
  services.openssh.settings.PasswordAuthentication = false;
}]; }).config.system.build.toplevel.drvPath"""


def check_plan(plan):
    builds = re.findall(r"^  (/nix/store/\S+\.drv)$", plan, re.MULTILINE)
    if not builds:
        return
    graph = json.loads(subprocess.check_output(["nix", "derivation", "show", *builds]))
    for name, drv in graph["derivations"].items():
        if drv["system"] != "x86_64-openbsd":
            raise RuntimeError(f"Update needs a {drv['system']} builder: {name}")
        attrs = drv.get("structuredAttrs") or drv["env"]
        # Nixpkgs builds generated files and substituted scripts locally by design.
        if attrs.get("preferLocalBuild") in (True, "1"):
            if attrs.get("allowSubstitutes") in (False, ""):
                continue
            if attrs.get("buildCommand") and not (attrs.get("src") or attrs.get("srcs")):
                continue
        if drv["name"] in {"sshd.conf-final", "check-sshd-config", "doas-conf", "rc.order"}:
            continue
        raise RuntimeError(f"Update requires an uncached package: {name}")


def check_guest_plan(guest, installable):
    offset = guest.log.stat().st_size
    guest.run(f"nix build --log-format raw --dry-run {installable}")
    with guest.log.open("rb") as console:
        console.seek(offset)
        check_plan(console.read().decode(errors="replace").replace("\r", ""))


class CacheHandler(SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass


def locked_sources(reference):
    # Check the lock independently of the release bundle's source inventory.
    archive = json.loads(
        subprocess.check_output(["nix", "flake", "archive", "--accept-flake-config", "--dry-run", "--json", reference])
    )
    nodes = [archive]
    sources = set()
    while nodes:
        node = nodes.pop()
        if "path" in node:
            sources.add(node["path"])
        nodes.extend(node["inputs"].values())
    return sorted(sources)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", help="flake providing the previous native VM")
    parser.add_argument("target", help="published flake revision to check inside the guest")
    parser.add_argument("--cache", type=Path, help="expose only this binary cache to the guest")
    parser.add_argument("--public-key", help="trusted signing key for the candidate cache")
    args = parser.parse_args()
    if bool(args.cache) != bool(args.public_key):
        parser.error("--cache and --public-key must be used together")
    if os.uname().machine != "x86_64" or not os.access("/dev/kvm", os.R_OK | os.W_OK):
        parser.error("this test requires amd64 KVM")

    installable = args.target + "#native-system"
    trust = "--no-accept-flake-config" if args.cache else "--accept-flake-config"

    evaluate = ["nix", "eval", "--log-format", "raw", trust, "--raw"]

    def custom_eval(reference):
        return [reference + "#lib.mkNativeSystem", "--apply", CUSTOM_SYSTEM]

    # Keep the derivations on the host so we can inspect the guest's build plan.
    custom_drv = subprocess.check_output(evaluate + custom_eval(args.target), stdin=subprocess.DEVNULL, text=True)
    system = subprocess.check_output(
        ["nix", "eval", "--accept-flake-config", "--raw", installable + ".outPath"], text=True
    )
    reference = args.target
    if args.cache:
        reference = subprocess.check_output(
            [
                "nix",
                "eval",
                "--impure",
                "--accept-flake-config",
                "--raw",
                "-f",
                ROOT / "tools/cache-bundle.nix",
                "--argstr",
                "flakeRef",
                args.target,
                "reference",
            ],
            text=True,
        )
    sources = locked_sources(reference) if args.cache else []
    # With the locked sources in place, evaluation must work without downloading the seed.
    if args.cache:
        evaluate += ["--offline", "--no-eval-cache"]
    target = reference + "#native-system.drvPath"
    network = []
    cache = "http://10.0.2.100"
    os.environ["NIX_VM_ACCEL"] = "kvm"
    with tempfile.TemporaryDirectory(prefix="nix-openbsd-cache-vm.") as directory, ExitStack() as stack:
        if args.cache:
            socat = shutil.which("socat")
            if not socat:
                parser.error("the isolated cache test requires socat")
            handler = partial(CacheHandler, directory=args.cache)
            server = stack.enter_context(ThreadingHTTPServer(("127.0.0.1", 0), handler))
            thread = Thread(target=server.serve_forever)
            thread.start()
            stack.callback(thread.join)
            stack.callback(server.shutdown)
            forward = f"tcp:10.0.2.100:80-cmd:{socat} STDIO TCP:127.0.0.1:{server.server_port}"
            network = ["-set", "netdev.net0.restrict=on", "-set", "netdev.net0.guestfwd=" + forward]
        work = Path(directory)
        launcher = work / "launcher"
        subprocess.run(
            ["nix", "build", "--accept-flake-config", args.baseline + "#native-vm", "-o", launcher], check=True
        )
        log = work / "console.log"
        try:
            with Guest(launcher, work / "state", log, timeout=900, extra_args=network) as guest:
                if args.cache:
                    settings = f"substituters = {cache}\ntrusted-public-keys = {args.public_key}\nrequire-sigs = true"
                    guest.run("export NIX_REMOTE=local XDG_DATA_HOME=$(mktemp -d) NIX_CONFIG=" + shlex.quote(settings))
                    guest.run('test "$(nix config show substituters)" = ' + shlex.quote(cache))
                    for source in sources:
                        guest.run(shlex.join(["nix", "copy", "--log-format", "raw", "--from", cache, source]))
                # Check a user's rebuild before the published closure warms the store.
                guest.run(f"custom=$({shlex.join(evaluate + custom_eval(reference))} </dev/null)")
                guest.run(f'test "$custom" = {shlex.quote(custom_drv)}')
                guest.run(f"systemDrv=$({shlex.join([*evaluate, target])} </dev/null)")
                check_guest_plan(guest, '"$custom^out"')
                guest.run(f"target={shlex.quote(system)}")
                guest.run('! nix-store --check-validity "$target"')
                check_guest_plan(guest, '"$systemDrv^out"')
                guest.run('nix build --log-format raw --no-link "$custom^out"')
                guest.run('nix build --log-format raw --no-link "$systemDrv^out"')
                guest.run('nix-store --verify-path "$target"')
                # On the first image only openbsd-rebuild accepts --store-path.
                guest.run(
                    "rebuild=$(command -v openbsd-rebuild || command -v nixos-rebuild) "
                    '&& "$rebuild" boot --store-path "$target"'
                )
            log = work / "reboot.log"
            with Guest(launcher, work / "state", log, timeout=900, extra_args=network) as guest:
                guest.run(f'test "$(readlink -f /run/booted-system)" = {shlex.quote(system)}')
                guest.run("test -x /bin/sh && test /bin/sh -ef /usr/bin/sh")
                guest.run("/etc/rc.d/sshd check && /etc/rc.d/nix_daemon check")
                guest.run("nix store ping --store daemon")
        except Exception:
            if log.exists():
                print(log.read_text(errors="replace")[-5000:], file=sys.stderr)
            raise
    print("PASS: rebuilt the custom configuration and booted the release system")


if __name__ == "__main__":
    main()
