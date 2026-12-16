"""Run native checks on private copies of a prepared OpenBSD VM."""

import json
import secrets
import shlex
import tempfile
from pathlib import Path

from guest import SOURCE, Guest, fixture_parser, private_disk, read_result


def proof_command(fixtures, script, *args):
    return [str(fixtures / "python3/bin/python3"), "-B", str(fixtures / script), str(fixtures), *args]


def managed(args, work):
    work.mkdir()
    fixtures = args.fixtures
    phases = {}
    with private_disk(args.vm_state, work / "state", args.keep) as state:
        with Guest(args.launcher, state, work / "select-boot.log") as guest:
            system = fixtures / "managedSystems/a"
            guest.run(shlex.join(["nixos-rebuild", "boot", "--store-path", str(system)]), args.timeout)
        for phase in args.plan["managedPhases"]:
            log = work / (phase + ".log")
            with Guest(args.launcher, state, log) as guest:
                guest.run(shlex.join(proof_command(fixtures, "tests/managed.py", phase)), args.timeout)
            phases[phase] = read_result(log, "MANAGED_SANDBOX")
        assert len({result["binary"] for result in phases.values()}) == 1
        results = {"result": "passed", "phases": phases}
        (work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
        return results


def isolation(args, work, state):
    fixtures = args.fixtures
    log, reboot = work / "console.log", work / "reboot.log"
    checkpoint = "/var/tmp/nix-isolation-reboot-" + secrets.token_hex(8) + ".json"
    proof = proof_command(fixtures, "tests/proof.py")
    with Guest(args.launcher, state, log) as guest:
        guest.run("/etc/rc.d/nix_daemon check")
        guest.run(shlex.join(proof), args.timeout)
        guest.run(shlex.join([*proof, "--prepare-reboot", checkpoint]), args.timeout)
    results = read_result(log, "ISOLATION", "ISOLATION_RUNTIME_PASS", "ISOLATION_REBOOT_READY")
    with Guest(args.launcher, state, reboot) as guest:
        guest.run("/etc/rc.d/nix_daemon check")
        guest.run(shlex.join([*proof, "--resume-reboot", checkpoint]), args.timeout)
    resumed = read_result(reboot, "ISOLATION_REBOOT", "ISOLATION_REBOOT_PASS")
    assert resumed["binary"] == results["binary"]
    group = "flaggedOrdinaryAndFixedOutputRootsRecoverAfterReboot"
    assert resumed[group] == "passed"
    results[group] = "passed"
    results["managedDaemon"] = managed(args, work / "managed")
    results["managedDaemonBootRestartSwitchAndRollback"] = "passed"
    return results


def check(args, work, state):
    if "managedPhases" in args.plan:
        return isolation(args, work, state)

    log = work / "console.log"
    user = args.plan.get("user")
    if user:
        script = SOURCE / "tests" / args.suite / "check.sh"
        command = shlex.join(["bash", str(script), str(args.fixtures), str(SOURCE)])
        command = ["su", "-l", user, "-c", command]
    else:
        flags = ["--workflows-only"] if args.workflows_only else []
        command = proof_command(args.fixtures, f"source/tests/{args.suite}/proof.py", str(args.timeout), *flags)
    with Guest(args.launcher, state, log) as guest:
        guest.run(shlex.join(command), args.timeout)
    if user:
        return {"result": "passed"}
    return read_result(log, args.marker, args.marker + "_RUNTIME_PASS")


def main():
    parser, suites = fixture_parser(__doc__, "guest")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--workflows-only", action="store_true")
    mode.add_argument("--managed-only", action="store_true")
    args = parser.parse_args()
    args.plan = suites[args.suite]
    if args.managed_only and "managedPhases" not in args.plan:
        parser.error("--managed-only requires isolation")
    if args.workflows_only and not args.plan.get("workflows"):
        parser.error("--workflows-only requires sandbox-packages")
    args.fixtures = args.fixtures.resolve(strict=True)
    work = Path(tempfile.mkdtemp(prefix=f"nixopenbsd-{args.suite}."))
    print(f"{args.suite} tests: {work}", flush=True)
    if args.managed_only:
        args.marker = "MANAGED_SANDBOX"
        results = managed(args, work / "managed")
    else:
        args.marker = args.suite.upper().replace("-", "_")
        with private_disk(args.vm_state, work / "state", args.keep) as state:
            results = check(args, work, state)
    (work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
    print(args.marker + "_RUNTIME_PASS", flush=True)


if __name__ == "__main__":
    main()
