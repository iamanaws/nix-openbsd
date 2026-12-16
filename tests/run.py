"""Run focused OpenBSD regression suites, or the complete set with --all."""

import argparse
import json
import os
import platform
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from functools import cached_property
from pathlib import Path
from xml.etree import ElementTree as ET

from guest import SOURCE, load_suites

SUITES = load_suites()
BASELINE = "github:iamanaws/nix-openbsd/openbsd-8.0"


def arguments(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument(
        "--suite", choices=SUITES, action="append", help="run only this suite; repeat to select several"
    )
    selection.add_argument(
        "--package",
        action="append",
        metavar="CHECK",
        help="run only this OpenBSD package check; repeat to select several",
    )
    selection.add_argument(
        "--all", "--full", action="store_true", help="include the long native toolchain and runtime suites"
    )
    parser.add_argument("--list", action="store_true", help="list suites without building or booting a VM")
    parser.add_argument("--work-dir", type=Path, help="empty directory for logs and CI reports")
    parser.add_argument("--keep", action="store_true", help="also retain successful test disks")
    parser.add_argument("--vm-state", type=Path, help="copy a stopped native VM for faster fixture preparation")
    parser.add_argument(
        "--live-only", action="store_true", help="skip reboots, GC and console recovery in selected generation suites"
    )
    parser.add_argument(
        "--workflows-only", action="store_true", help="run only the five tool projects in --suite sandbox-packages"
    )
    parser.add_argument("--baseline", default=BASELINE, help="published native VM used to build new test inputs")
    parser.add_argument(
        "--timeout",
        type=int,
        help="seconds per suite; defaults to 1 hour, 2 hours for isolation, or 24 hours for native suites",
    )
    parser.add_argument(
        "--host-system", default=platform.machine() + "-" + platform.system().lower(), help=argparse.SUPPRESS
    )
    args = parser.parse_args(argv)
    if args.timeout is not None and args.timeout <= 0:
        parser.error("--timeout must be positive")
    for enabled, option, supported in [
        (args.live_only, "--live-only", [name for name, suite in SUITES.items() if suite["runner"] == "generation"]),
        (args.workflows_only, "--workflows-only", [name for name, suite in SUITES.items() if suite.get("workflows")]),
    ]:
        if enabled and (not args.suite or not set(args.suite).issubset(supported)):
            parser.error(f"{option} requires --suite " + ", ".join(supported))
    return args


def select_suites(args):
    if args.package:
        return ["packages"]
    if args.suite:
        return list(dict.fromkeys(args.suite))
    groups = {"regular", "extended"} if args.all else {"regular"}
    return [name for name, suite in SUITES.items() if suite.get("group", "regular") in groups]


def write_reports(work, results):
    failed = sum(r["result"] in ("failed", "interrupted") for r in results)
    skipped = sum(r["result"] == "skipped" for r in results)
    (work / "results.json").write_text(
        json.dumps(
            {
                "source": str(SOURCE),
                "result": "failed" if failed else "passed",
                "suites": results,
            },
            indent=2,
        )
        + "\n"
    )
    report = ET.Element(
        "testsuite",
        name="nix-openbsd",
        tests=str(len(results)),
        failures=str(failed),
        skipped=str(skipped),
        time=f"{sum(r['seconds'] for r in results):.3f}",
    )
    for result in results:
        case = ET.SubElement(report, "testcase", name=result["suite"], time=f"{result['seconds']:.3f}")
        if result["result"] == "skipped":
            ET.SubElement(case, "skipped", message=result["error"])
        elif result["result"] != "passed":
            ET.SubElement(case, "failure", message=result["error"]).text = result["log"]
        ET.SubElement(case, "system-out").text = "Log: " + result["log"]
    ET.ElementTree(report).write(work / "junit.xml", encoding="utf-8", xml_declaration=True)
    return 1 if failed else 0


def run_suites(runtime):
    work = runtime.work
    results = []
    status = 0
    blocked = False
    for name in runtime.steps():
        log = work / (name + ".log")
        started = time.monotonic()
        result = {"suite": name, "result": "passed", "log": str(log), "error": ""}
        if blocked and SUITES[name]["fixtures"]:
            result.update(result="skipped", error="Fixture preparation failed", log=str(work / "prepare.log"))
        else:
            print(f"RUN {name}: {log}", flush=True)
            try:
                runtime.run_suite(name, log)
            except KeyboardInterrupt:
                result.update(result="interrupted", error="Interrupted")
            except Exception as error:  # noqa: BLE001 - Report failures and continue independent suites.
                result.update(result="failed", error=str(error))
                if name == "prepare":
                    blocked = True
        result["seconds"] = round(time.monotonic() - started, 3)
        results.append(result)
        print(
            f"{result['result'].upper()} {name} ({result['seconds']:.1f}s)"
            + (": " + result["error"] if result["error"] else ""),
            flush=True,
        )
        status = write_reports(work, results)
        if result["result"] == "interrupted":
            return 130
    return status


class Runtime:
    def __init__(self, args, suites, work):
        self.args, self.suites, self.work = args, suites, work
        self.ref = "path:" + str(SOURCE)
        self.env = os.environ | {
            "PYTHONDONTWRITEBYTECODE": "1",
            "NIX_VM_CORES": os.environ.get("NIX_VM_CORES", "2"),
            "NIX_VM_MEMORY": os.environ.get("NIX_VM_MEMORY", "4096"),
            "NIX_VM_DISK_READ_BPS": os.environ.get("NIX_VM_DISK_READ_BPS", "41943040"),
            "NIX_VM_DISK_WRITE_BPS": os.environ.get("NIX_VM_DISK_WRITE_BPS", "20971520"),
        }
        # The older cross-built runners use QEMU_OPTS instead of NIX_VM_DISK_*.
        self.env["QEMU_OPTS"] = (
            "-set drive.drive1.cache.direct=on "
            "-set drive.drive1.bps_rd=" + self.env["NIX_VM_DISK_READ_BPS"] + " "
            "-set drive.drive1.bps_wr=" + self.env["NIX_VM_DISK_WRITE_BPS"] + " " + os.environ.get("QEMU_OPTS", "")
        )
        if args.keep:
            self.env["OPENBSD_VM_KEEP_TMP"] = "1"
        self.prepared: dict[str, str] = {}

    def command(self, args, capture=False, env=None) -> str:
        args = list(map(str, args))
        with self.log.open("ab", buffering=0) as log:
            log.write(("$ " + shlex.join(args) + "\n").encode())
            process = subprocess.Popen(
                args,
                stdout=subprocess.PIPE if capture else log,
                stderr=log,
                env=env or self.env,
                start_new_session=True,
            )
            try:
                output, _ = process.communicate(timeout=max(0, self.deadline - time.monotonic()))
            except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
                process.send_signal(signal.SIGINT)
                try:
                    process.wait(timeout=100)
                except subprocess.TimeoutExpired:
                    os.killpg(process.pid, signal.SIGKILL)
                    process.wait()
                if isinstance(error, subprocess.TimeoutExpired):
                    raise TimeoutError(f"Timed out after {self.timeout}s. See {self.log}") from error
                raise
            if process.returncode:
                raise RuntimeError(f"{Path(args[0]).name} exited with status {process.returncode}. See {self.log}")
            return output.decode().strip() if output is not None else ""

    def target_args(self):
        return [
            "--impure",
            "--file",
            str(SOURCE / "tests/targets.nix"),
            "--argstr",
            "flakeRef",
            str(SOURCE),
            "--argstr",
            "system",
            self.args.host_system,
        ]

    def build(self, name, installables, extra=()):
        link = self.work / "outputs" / name
        link.parent.mkdir(exist_ok=True)
        limits = [] if name == "local" else ["--max-jobs", "1", "--cores", "2"]
        self.command(
            [
                "nix",
                "build",
                "--accept-flake-config",
                *limits,
                "--builders",
                "",
                "--out-link",
                link,
                *extra,
                *installables,
            ]
        )
        return link.resolve(strict=True)

    @cached_property
    def fresh_launcher(self):
        return self.build("native-vm", [self.ref + "#native-vm"])

    @cached_property
    def prepared_launcher(self):
        qemu = self.command(["nix", "eval", "--raw", *self.target_args(), "qemu.outPath"], capture=True)
        self.env["PATH"] = qemu + "/bin:" + self.env["PATH"]
        return self.build("prepared-launcher", ["preparedLauncher"], self.target_args())

    def prepare(self):
        selection = json.dumps({"packages": self.args.package or [], "workflowsOnly": self.args.workflows_only})
        expected = json.loads(
            self.command(
                [
                    "nix",
                    "eval",
                    "--json",
                    *self.target_args(),
                    "--argstr",
                    "selection",
                    selection,
                    "--argstr",
                    "suites",
                    " ".join(self.suites),
                    "nativePaths",
                ],
                capture=True,
            )
        )
        targets = self.work / "native-targets.json"
        targets.write_text(json.dumps(expected, indent=2) + "\n")
        starter = (
            self.prepared_launcher
            if self.args.vm_state
            else self.build("baseline-launcher", [self.args.baseline + "#native-vm"])
        )
        command = [
            sys.executable,
            "-B",
            SOURCE / "tests/prepare.py",
            "--source",
            SOURCE,
            "--launcher",
            starter,
            "--work-dir",
            self.work / "native-preparation",
            "--targets",
            targets,
            "--selection",
            selection,
            "--timeout",
            str(self.timeout),
        ]
        if self.args.vm_state:
            command += ["--vm-state", self.args.vm_state.resolve(strict=True)]
        if any(SUITES[name].get("allowToolchain") for name in self.suites):
            command += ["--allow-toolchain"]
        self.command(command)
        self.prepared = expected

    def steps(self):
        pending = True
        for name in self.suites:
            suite = SUITES[name]
            # Time preparation separately within the first dependent suite's deadline.
            self.timeout = self.args.timeout or suite.get("timeout", 3600)
            self.deadline = time.monotonic() + self.timeout
            if pending and suite["fixtures"]:
                pending = False
                yield "prepare"
            yield name

    def run_suite(self, name, log):
        self.log = log
        directory = self.work / name
        directory.mkdir()
        self.env["TMPDIR"] = str(directory)
        if name == "prepare":
            return self.prepare()
        suite = SUITES[name]
        runner = suite["runner"]
        if runner == "local":
            self.build("local", [self.ref + "#checks." + self.args.host_system + ".local"])
        elif runner == "base":
            self.command(["bash", SOURCE / "tests/base/run.sh", "--max-jobs", "1", "--cores", "2", "--builders", ""])
        elif runner == "native":
            extra = self.target_args() + [
                "--arg",
                "cores",
                os.environ.get("NIX_VM_CORES", "8"),
                "--arg",
                "memorySize",
                os.environ.get("NIX_VM_MEMORY", "16384"),
            ]
            native = self.build("native", ["native"], extra)
            self.command(
                [native / "bin/test-openbsd-native", *suite["flags"]],
                env=self.env | {"OPENBSD_VM_TIMEOUT": str(self.timeout)},
            )
        elif runner == "packages":
            # The guest already ran the checks. Verify the imported outputs.
            outputs = sorted(Path(self.prepared[name]).iterdir())
            if not outputs:
                raise RuntimeError("No package checks were imported")
            if self.args.package:
                requested = sorted(set(self.args.package))
                imported = [path.name for path in outputs]
                if imported != requested:
                    raise RuntimeError(f"Requested package checks {requested}, imported {imported}")
            self.command(["nix-store", "--check-validity", *(path.resolve(strict=True) for path in outputs)])
        elif runner in ('guest', 'network'):
            inputs = self.prepared
            command = [sys.executable, '-B', SOURCE / ('tests/' + name + '/run.py'),
                       '--source', SOURCE, '--launcher', self.prepared_launcher,
                       '--fixtures', inputs[name], '--timeout', str(self.timeout),
                       '--vm-state', self.work / 'native-preparation/state']
            if self.args.keep:
                command.append('--keep')
            if name == 'sandbox-packages' and self.args.workflows_only:
                command.append('--workflows-only')
            self.command(command)
        elif runner == 'vm':
            command = [sys.executable, '-B', SOURCE / 'tests/vm/run.py', SOURCE,
                       '--timeout', str(self.timeout), '--builders', '']
            if name == 'workflow':
                command.append('--system-workflow')
            if self.args.keep:
                command.append('--keep')
            self.command(command)
        else:
            inputs = self.prepared
            fixtures = Path(inputs[name])
            suite = 'live' if name in ('generations', 'cron-fallback') else name
            command = [sys.executable, '-B', SOURCE / 'tests/generations/run.py',
                       '--source', SOURCE, '--launcher', self.prepared_launcher,
                       '--base-system', inputs['base'], '--system-a', fixtures / 'a',
                       '--system-b', fixtures / 'b',
                       f'--{suite}-fixtures', fixtures,
                       '--timeout', str(self.timeout),
                       '--vm-state', self.work / 'native-preparation/state']
            if self.args.live_only:
                command.append('--live-only')
            if self.args.keep:
                command.append('--keep')
            self.command(command)

    def cleanup(self, success):
        if success and not self.args.keep and self.prepared:
            shutil.rmtree(self.work / "native-preparation/state")
            shutil.rmtree(self.work / "native-preparation/roots")


def main(argv=None):
    args = arguments(argv)
    if args.list:
        for name, suite in SUITES.items():
            print(f"{name:15} {suite['description']}")
        return 0
    suites = select_suites(args)
    if args.host_system != "x86_64-linux" and suites != ["local"]:
        raise SystemExit("VM suites currently require x86_64-linux; --suite local is portable.")
    if suites != ["local"] and os.environ.get("NIX_VM_ACCEL") == "kvm" and not os.access("/dev/kvm", os.R_OK | os.W_OK):
        raise SystemExit("NIX_VM_ACCEL=kvm requires read and write access to /dev/kvm.")
    work = args.work_dir.resolve() if args.work_dir else Path(tempfile.mkdtemp(prefix="nixopenbsd-tests."))
    work.mkdir(parents=True, exist_ok=True)
    if any(work.iterdir()):
        raise SystemExit("--work-dir must be empty")
    print(f"Test results: {work}", flush=True)
    runtime = Runtime(args, suites, work)
    code = run_suites(runtime)
    runtime.cleanup(code == 0)
    print(f"Reports: {work / 'results.json'} and {work / 'junit.xml'}", flush=True)
    return code


if __name__ == "__main__":
    sys.exit(main())
