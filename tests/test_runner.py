"""Check focused selection, CI failures and the native fixture transfer protocol."""

import contextlib
import io
import json
import re
import subprocess
import tempfile
import unittest
from itertools import chain, repeat
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.request import Request, urlopen
from xml.etree import ElementTree as ET

import guest
import prepare
import run as runner
from generations import run as generations


class SelectionTests(unittest.TestCase):
    def test_focused_suites_exclude_unrequested_work(self):
        args = runner.arguments(["--suite", "dns"])
        self.assertEqual(runner.select_suites(args), ["dns"])
        args = runner.arguments(["--suite", "dns", "--suite", "local", "--suite", "dns"])
        self.assertEqual(runner.select_suites(args), ["dns", "local"])

    def test_regular_and_all_selections(self):
        regular = runner.select_suites(runner.arguments([]))
        self.assertEqual(regular[:2], ["local", "base"])
        self.assertFalse(set(regular) & {"native", "bootstrap", "toolchain", "cxx", "nix"})
        self.assertNotIn("sandbox-packages", regular)
        self.assertNotIn("sandbox-nix", regular)
        self.assertEqual(runner.select_suites(runner.arguments(["--suite", "sandbox-packages"])), ["sandbox-packages"])
        for flag in ["--all", "--full"]:
            all_suites = runner.select_suites(runner.arguments([flag]))
            self.assertEqual(set(all_suites), set(regular) | {"native", "sandbox-packages", "sandbox-nix"})
            self.assertEqual(len(all_suites), len(set(all_suites)))

    def test_all_and_focus_cannot_silently_override_each_other(self):
        for argv in [
            ["--all", "--suite", "dns"],
            ["--all", "--package", "lua"],
            ["--suite", "packages", "--package", "lua"],
        ]:
            with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                runner.arguments(argv)

    def test_live_only_requires_explicit_generation_suites(self):
        for argv in [["--all"], [], ["--suite", "packages"], ["--suite", "dns", "--suite", "local"]]:
            with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                runner.arguments([*argv, "--live-only"])
        args = runner.arguments(["--suite", "dns", "--suite", "generations", "--live-only"])
        self.assertEqual(runner.select_suites(args), ["dns", "generations"])
        self.assertTrue(args.live_only)

    def test_package_selection_reaches_host_and_guest(self):
        for argv in [[], ["--all"], ["--suite", "isolation"]]:
            with self.subTest(argv=argv), contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                runner.arguments([*argv, "--workflows-only"])
        for suite, argv, checks in [
            ("packages", ["--suite", "packages"], []),
            ("packages", ["--package", "lua", "--package", "libevent"], ["lua", "libevent"]),
            ("sandbox-packages", ["--suite", "sandbox-packages", "--workflows-only"], []),
        ]:
            with self.subTest(argv=argv), tempfile.TemporaryDirectory() as directory:
                work = Path(directory)
                args = runner.arguments([*argv, "--vm-state", directory])
                self.assertEqual(runner.select_suites(args), [suite])
                runtime = runner.Runtime(args, [suite], work)
                runtime.prepared_launcher = Path("/launcher")
                fixtures = work / "fixtures"
                fixtures.mkdir()
                outputs = [fixtures / name for name in sorted(checks or ["lua"])]
                for output in outputs:
                    output.touch()
                with patch.object(runtime, "command", return_value=json.dumps({suite: str(fixtures)})) as command:
                    for step in runtime.steps():
                        runtime.run_suite(step, work / f"{step}.log")
                host, guest, *rest = [call.args[0] for call in command.call_args_list]
                selection = host[host.index("selection") + 1]
                self.assertEqual(json.loads(selection), {"packages": checks, "workflowsOnly": args.workflows_only})
                self.assertEqual(guest[guest.index("--selection") + 1], selection)
                if args.workflows_only:
                    self.assertIn("--workflows-only", rest[0])
                    self.assertEqual(rest[0][2].name, "runtime.py")
                else:
                    self.assertEqual(rest[0], ["nix-store", "--check-validity", *outputs])

    def test_incomplete_package_selection_fails(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            args = runner.arguments(["--package", "lua", "--package", "libevent"])
            runtime = runner.Runtime(args, ["packages"], work)
            fixtures = work / "fixtures"
            fixtures.mkdir()
            (fixtures / "lua").touch()
            runtime.prepared = {"packages": str(fixtures)}
            with patch.object(runtime, "command"), self.assertRaisesRegex(RuntimeError, "libevent"):
                runtime.run_suite("packages", work / "packages.log")

    def test_listing_needs_no_nix_or_vm(self):
        with (
            patch.object(runner, "Runtime", side_effect=AssertionError("Unexpected test run")),
            contextlib.redirect_stdout(io.StringIO()) as output,
        ):
            self.assertEqual(runner.main(["--list"]), 0)
        self.assertIn("dns", output.getvalue())

    def test_required_kvm_is_checked_before_vm_preparation(self):
        with (
            patch.dict(runner.os.environ, NIX_VM_ACCEL="kvm"),
            patch.object(runner.os, "access", return_value=False),
            patch.object(runner, "Runtime", side_effect=AssertionError("Unexpected test run")),
            self.assertRaisesRegex(SystemExit, "/dev/kvm"),
        ):
            runner.main(["--suite", "dhcp", "--host-system", "x86_64-linux"])

    def test_focused_runtime_forwards_live_only_and_timeout(self):
        for name, suite in guest.load_suites("generation").items():
            with self.subTest(suite=name), tempfile.TemporaryDirectory() as directory:
                work = Path(directory)
                args = runner.arguments(["--suite", name, "--live-only", "--timeout", "1200"])
                runtime = runner.Runtime(args, [name], work)
                runtime.prepared = {"base": directory, name: directory}
                for path in ["a", "b"]:
                    (work / path).mkdir(parents=True)
                with (
                    patch.object(runtime, "prepare"),
                    patch.object(runtime, "build", return_value=work) as build,
                    patch.object(runtime, "command") as command,
                ):
                    for step in runtime.steps():
                        runtime.run_suite(step, work / f"{step}.log")
                argv = command.call_args.args[0]
                options = list(map(str, argv[3:]))
                build.assert_called_once_with("native-vm", [runtime.ref + "#native-vm"])
                selected = generations.arguments(options)
                self.assertEqual(selected.launcher, work)
                self.assertEqual((selected.suite, selected.fixtures, selected.timeout), (name, work, 1200))
                self.assertEqual(generations.phases(selected), ["install", "a"])
                self.assertEqual((selected.system_a, selected.system_b), (work / "a", work / "b"))
                payload = work / "public"
                payload.mkdir()
                if name == "doas":
                    (work / "coreutils").mkdir()
                with patch.object(generations, "closure", return_value=set()):
                    generations.prepare(selected, payload)
                self.assertEqual(
                    {p.name for p in payload.iterdir()},
                    {"phase.sh", *(Path(s).name for s in suite["scripts"])},
                )
                options.remove("--live-only")
                expected = ["install", "a", "b"]
                if name != "cron-fallback":
                    expected.extend(["rollback", "recovery"])
                self.assertEqual(generations.phases(generations.arguments(options)), expected)
                recovery = [*options, "--recovery-state", directory]
                if name == "cron-fallback":
                    with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                        generations.arguments(recovery)
                else:
                    self.assertEqual(generations.phases(generations.arguments(recovery)), ["recovery"])


class ReportTests(unittest.TestCase):
    def check_failure(self, failure, expected):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            runtime = runner.Runtime(runner.arguments([]), ["dns", "local", "logging"], work)
            deadlines = {}

            def run(name, log):
                log.touch()
                deadlines[name] = runtime.deadline
                if name == failure:
                    raise RuntimeError("failed " + name)

            with patch.object(runtime, "run_suite", run), contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(runner.run_suites(runtime), 1)
            report = json.loads((work / "results.json").read_text())
            self.assertEqual(report["result"], "failed")
            self.assertEqual([r["suite"] for r in report["suites"]], ["prepare", "dns", "local", "logging"])
            self.assertEqual([r["result"] for r in report["suites"]], expected)
            xml = ET.parse(work / "junit.xml").getroot()
            self.assertEqual(xml.attrib["failures"], "1")
            failure_node = xml.find("testcase/failure")
            assert failure_node is not None
            self.assertEqual(failure_node.get("message"), "failed " + failure)
            self.assertEqual(len(xml.findall("testcase/skipped")), expected.count("skipped"))
            return deadlines

    def test_preparation_failure_skips_only_dependent_suites(self):
        deadlines = self.check_failure("prepare", ["failed", "skipped", "passed", "skipped"])
        self.assertEqual(list(deadlines), ["prepare", "local"])

    def test_suite_failure_does_not_block_later_suites(self):
        deadlines = self.check_failure("dns", ["passed", "failed", "passed", "passed"])
        self.assertEqual(deadlines["prepare"], deadlines["dns"])


class GuestTests(unittest.TestCase):
    def test_negative_checks_reject_broken_queries(self):
        library = Path(__file__).with_name("assertions.sh")
        for command, expected in [
            ("excludes temporary printf permanent", True),
            ("excludes temporary printf temporary", False),
            ("excludes temporary false", False),
            ("excludes temporary missing-query", False),
            ("expect_failure false", True),
            ("expect_failure true", False),
            ("expect_failure missing-query", False),
            ("expect_failure bash -c 'exit 2'", False),
        ]:
            with self.subTest(command=command):
                result = subprocess.run(
                    ["bash", "-euo", "pipefail", "-c", 'source "$0"; ' + command, library],
                    check=False,
                    capture_output=True,
                )
                self.assertEqual(result.returncode == 0, expected, result.stderr)

    def test_results_require_a_complete_marker_and_one_success_record(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "console.log"
            passed = 'CHECK_RESULT {"result":"passed"}\n'
            log.write_text(passed + "CHECK_PASS\n")
            self.assertEqual(guest.read_result(log, "CHECK", "CHECK_PASS"), {"result": "passed"})
            for text in [
                "CHECK_RESULT {}\nCHECK_PASS",
                passed + "CHECK_PASS_EXTRA",
                passed * 2 + "CHECK_PASS",
                'CHECK_RESULT {"result":"failed"}\nCHECK_PASS',
            ]:
                log.write_text(text)
                with self.subTest(text=text), self.assertRaises(AssertionError):
                    guest.read_result(log, "CHECK", "CHECK_PASS")

    def test_private_disks_retain_failures_and_keep_requests(self):
        with (
            tempfile.TemporaryDirectory() as directory,
            patch.object(guest, "clone_state", side_effect=lambda _, p: p.mkdir()),
        ):
            work = Path(directory)
            for keep in (True, False):
                with guest.private_disk(work, work / str(keep), keep) as state:
                    self.assertTrue(state.is_dir())
                self.assertEqual(state.exists(), keep)
            with self.assertRaises(TimeoutError), guest.private_disk(work, work / "failed", False):
                raise TimeoutError
            self.assertTrue((work / "failed").is_dir())

    def test_fresh_vms_share_a_launcher_and_keep_separate_state(self):
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stdout(io.StringIO()):
            root = Path(directory)
            runtime = runner.Runtime(runner.arguments([]), ["vm", "workflow"], root)
            with (
                patch.object(runtime, "build", return_value=root) as build,
                patch.object(runtime, "command") as command,
            ):
                for name in runtime.steps():
                    if name != "prepare":
                        runtime.run_suite(name, root / f"{name}.log")
                        argv = command.call_args.args[0]
                        self.assertEqual(argv[argv.index("--launcher") + 1], root)
                        self.assertEqual(runtime.env["TMPDIR"], str(root / name))
                build.assert_called_once_with("native-vm", [runtime.ref + "#native-vm"])

            with patch.object(tempfile, "tempdir", directory):
                with guest.vm_workspace("vm", keep=True) as first:
                    (first / "state").mkdir()
                with guest.vm_workspace("generations", keep=False) as second:
                    (second / "state").mkdir()
                    (second / "console.log").touch()
                self.assertTrue((first / "state").exists())
                self.assertEqual(list(second.iterdir()), [second / "console.log"])

    def test_console_retries_only_the_missing_character(self):
        console = Mock()
        console.expect.side_effect = chain([None, None, TimeoutError()], repeat(None))
        generations.recover(console, "/system")
        sent = b"".join(call.args[0] for call in console.process.stdin.write.call_args_list)
        self.assertEqual(sent, b"seet init /system/bin/activate-init-nativeboot /system/kernel")
        console.expect.side_effect = [None, TimeoutError(), TimeoutError(), TimeoutError()]
        with self.assertRaises(TimeoutError):
            generations.recover(console, "/system")

    def test_peer_boots_start_before_login_and_stop_on_timeout(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            states = {role: work / role for role in ("server", "client")}
            processes = []
            popen = subprocess.Popen

            def start(*args, **kwargs):
                process = popen(["sleep", "60"], **kwargs)
                processes.append(process)
                return process

            def timeout(_):
                self.assertEqual(len(processes), 2)
                self.assertTrue(all(process.poll() is None for process in processes))
                raise TimeoutError("guest login timed out")

            with (
                patch.object(guest.subprocess, "Popen", side_effect=start),
                patch.object(guest.Guest, "login", timeout),
                self.assertRaisesRegex(TimeoutError, "guest login"),
                guest.install_guests(work, states, work),
            ):
                self.fail("guests became ready")
            for process in processes:
                self.assertIsNotNone(process.poll())
                self.assertTrue(process.stdin.closed)


class PreparationTests(unittest.TestCase):
    def prepare(self, work, upload=True):
        targets = {
            "dns": "/nix/store/" + "a" * 32 + "-dns-fixtures",
            "slaac": "/nix/store/" + "b" * 32 + "-slaac-tests",
        }

        closure = ("\n".join(targets.values()) + "\n").encode()
        missing = (targets["dns"] + "\n").encode()
        real_run = subprocess.run

        def cached_paths():
            return [str(link.readlink()) for link in work.glob("*/.gc-root")]

        def run_guest(command, _):
            match = re.search(r"http://[^ ]+", command)
            assert match is not None, command
            url = match.group().replace("10.0.2.2", "127.0.0.1")
            script = urlopen(url).read().decode()
            real_run(["bash", "-n"], input=script, text=True, check=True)
            self.assertEqual(script.count("nativeInputs"), 1)
            self.assertIn(json.dumps(targets), script)
            self.assertNotIn("generations", script)
            self.assertEqual(script.count("--dry-run"), 1)
            self.assertIn("Uncached toolchain inputs", script)
            endpoint = url.rsplit("/", 1)[0]
            request = Request(endpoint + "/missing", data=closure + b"\n" + closure)
            self.assertEqual(urlopen(request).read(), missing)
            self.assertEqual(cached_paths(), [targets["slaac"]])
            if upload:
                request = Request(endpoint + "/outputs.nar", data=b"NAR", method="PUT")
                self.assertEqual(urlopen(request).status, 200)

        def command(args, **kwargs):
            if "--import" in args:
                self.assertEqual(cached_paths(), [targets["slaac"]])
                self.assertEqual(kwargs["stdin"].read(), b"NAR")
            if "--add-root" in args:
                self.assertIn("--stdin", args)
                link = args[args.index("--add-root") + 1]
                if link.parent == work / "roots":
                    self.assertEqual(cached_paths(), [targets["slaac"]])
                    self.assertEqual(kwargs["input"], closure.decode())
                else:
                    self.assertEqual(kwargs["input"], targets["slaac"] + "\n")
                    link.symlink_to(targets["slaac"])

        with (
            patch.object(prepare, "Guest") as guest,
            patch.object(prepare.subprocess, "check_output", return_value=missing) as query,
            patch.object(prepare.subprocess, "run", side_effect=command),
        ):
            guest.return_value.__enter__.return_value.run.side_effect = run_guest
            prepare.prepare(Path("/source"), Path("/launcher"), work, targets, 10)
        query.assert_called_once_with(["nix-store", "--check-validity", "--print-invalid", "--stdin"], input=closure)
        self.assertEqual(cached_paths(), [])
        return targets

    def test_native_outputs_are_imported_and_recorded(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory) / "build"
            targets = self.prepare(work)
            self.assertEqual(json.loads((work / "results.json").read_text()), targets)
            self.assertFalse((work / "outputs.nar").exists())

    def test_missing_export_cannot_pass(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory) / "build"
            with self.assertRaisesRegex(RuntimeError, "did not export"):
                self.prepare(work, upload=False)
            self.assertFalse(list(work.glob("*/.gc-root")))
            self.assertFalse((work / "results.json").exists())


if __name__ == "__main__":
    unittest.main()
