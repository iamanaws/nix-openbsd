"""Build and verify fresh native packages with a regular daemon client."""

import json
import os
import pwd
import re
import secrets
import shlex
import subprocess
import sys
import tempfile
from contextlib import ExitStack
from pathlib import Path

from isolation import sandbox


def verify_builds(packages, nonce, paths, work, fixtures, env):
    intervals = {}
    for name, package in packages.items():
        log = subprocess.check_output(["nix-store", "--read-log", package["drvPath"]], env=env, text=True, timeout=120)
        (work / (name + ".log")).write_text(log)
        events = re.findall(r"^SANDBOX_PACKAGE_(START|END) (.+)$", log, re.MULTILINE)
        assert [event for event, _ in events] == ["START", "END"], (name, log[-6000:])
        start, end = [json.loads(value) for _, value in events]
        for event in [start, end]:
            assert event["nonce"] == nonce and event["package"] == name
            assert event["uid"] != 0 and event["domain"] in sandbox.DOMAINS
        assert start["uid"] == end["uid"] and start["domain"] == end["domain"]
        package["isolation"] = {"uid": start["uid"], "domain": start["domain"]}
        intervals[name] = start, end
        print("PASS fresh sandboxed package: " + name, flush=True)
    overlaps = [
        [a, b]
        for a, (start, end) in intervals.items()
        for b, (other, finished) in intervals.items()
        if a < b
        and max(start["time"], other["time"]) < min(end["time"], finished["time"])
        and start["uid"] != other["uid"]
        and start["domain"] != other["domain"]
    ]
    assert overlaps, "package builds did not overlap in separate domains"
    for option in ("--check-validity", "--verify-path"):
        subprocess.run(["nix-store", option, *paths], env=env, check=True, timeout=120)
    sandbox.clean_domains(fixtures)
    for uid in {package["isolation"]["uid"] for package in packages.values()}:
        processes = subprocess.run(
            ["ps", "-U", str(uid), "-o", "pid=,stat="], capture_output=True, text=True, timeout=120, check=False
        ).stdout
        assert not [line for line in processes.splitlines() if "Z" not in line], processes
    return overlaps


def consumers(fixtures, packages, work, workflows_only):
    directory = work / "consumers"
    directory.mkdir()
    user = pwd.getpwnam("bestie")
    os.chown(directory, user.pw_uid, user.pw_gid)
    for name, package in packages.items():
        for part, path in package["outputs"].items():
            (work / (name if part == "out" else f"{name}-{part}")).symlink_to(path)
    site = f"lib/python{sys.version_info.major}.{sys.version_info.minor}/site-packages"
    script = Path(__file__).parent / "sandbox-packages/consumers.sh"
    command = shlex.join(
        ["bash", str(script), str(fixtures), str(work), site, "workflows" if workflows_only else "full"]
    )
    with (work / "consumers.log").open("w") as log:
        result = subprocess.run(
            ["su", "-l", "bestie", "-c", command], stdout=log, stderr=subprocess.STDOUT, timeout=120, check=False
        )
    output = (work / "consumers.log").read_text()
    assert result.returncode == 0 and "SANDBOX_PACKAGE_CONSUMERS_PASS" in output, output


def build_packages(fixtures, timeout, recipe="sandbox-packages", *, workflows_only=False, managed=False):
    assert os.getuid() == 0
    source = (fixtures / "source").resolve(strict=True)
    work = Path(tempfile.mkdtemp(prefix="openbsd-" + recipe + ".", dir="/var/tmp"))
    work.chmod(0o755)
    print("Guest package logs: " + str(work), flush=True)
    outside = work / "outside"
    outside.write_text("readable host fixture\n")
    outside.chmod(0o644)
    nonce = secrets.token_hex(12)
    nix = sandbox.executable("nix")
    env = sandbox.client_env(None if managed else work) | {"NIX_LOG_NO_COLORS": "1"}
    with ExitStack() as stack:
        ports = stack.enter_context(sandbox.listeners())
        arguments = [
            str(source / ("tests/" + recipe + "/packages.nix")),
            "--argstr",
            "flakeRef",
            str(source),
            "--argstr",
            "nonce",
            nonce,
            "--argstr",
            "outside",
            str(outside),
            "--argstr",
            "ports",
            ports,
        ]
        if workflows_only:
            arguments += ["--arg", "workflowsOnly", "true"]
        packages = json.loads(
            subprocess.check_output(
                [
                    "nix-instantiate",
                    "--eval",
                    "--strict",
                    "--json",
                    *arguments,
                    "-A",
                    "metadata",
                ],
                env=env | {"NIX_REMOTE": "local"},
                text=True,
                timeout=120,
            )
        )
        assert packages, "no sandbox projects selected"
        paths = [path for package in packages.values() for path in package["outputs"].values()]
        assert all(not Path(path).exists() for path in paths), "fresh package output already exists"
        if managed:
            subprocess.run(["/etc/rc.d/nix_daemon", "check"], check=True)
        else:
            stack.enter_context(sandbox.stopped_system_daemon())
            stack.enter_context(sandbox.pf_disabled(fixtures / "pfctl/bin/pfctl"))
            options = sandbox.sandbox_options(1) + ["--option", "keep-failed", "true"]
            stack.enter_context(sandbox.private_daemon(nix.with_name("nix-daemon"), env, work / "daemon.log", options))
        argv = [
            "NIX_LOG_NO_COLORS=1",
            nix.with_name("nix-build"),
            *arguments,
            "--no-substitute",
            "--no-out-link",
            "--max-jobs",
            "4" if managed else "2",
            "--cores",
            "1",
        ]
        for name in packages:
            argv += ["-A", "packages." + name]
        with (work / "build.log").open("w") as stream:
            built = subprocess.run(
                sandbox.as_user(argv, env), stdout=stream, stderr=subprocess.STDOUT, timeout=timeout, check=False
            )
        assert built.returncode == 0, (work / "build.log").read_text()[-10000:]
        overlaps = verify_builds(packages, nonce, paths, work, fixtures, env)
        results = {
            "result": "passed",
            "nix": subprocess.check_output([nix, "--version"], env=env, text=True).strip(),
            "binary": str(nix),
            "logs": str(work),
            "packages": packages,
            "parallelBuilds": overlaps,
            "freshBuilds": "passed",
            "processAndDomainCleanup": "passed",
            "managedDaemon": managed,
        }
        if recipe == "sandbox-packages":
            consumers(fixtures, packages, work, workflows_only)
            results["regularUserConsumers"] = "passed"
        if "workflow-tools" in packages:
            results["nativeAPIWorkflows"] = json.loads((work / "workflow-tools/share/workflows.json").read_text())
        (work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
        return results
