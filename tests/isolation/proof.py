"""Exercise the OpenBSD sandbox through Nix's real daemon and builder lifecycle."""

import argparse
import fcntl
import grp
import hashlib
import json
import os
import pwd
import re
import resource
import secrets
import shlex
import signal
import socket
import stat
import subprocess
import tempfile
import threading
import time
from contextlib import ExitStack, contextmanager
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import sandbox
from helpers import run_helpers


def file_flags(path: Path) -> int:
    # Linux hosts lack st_flags. Require the real value in the OpenBSD guest.
    info = path.stat()
    flags = getattr(info, "st_flags", None)
    if flags is None:
        raise RuntimeError("OpenBSD file flags are required")
    return flags


def main():
    assert os.getuid() == 0
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixtures", type=Path)
    phase = parser.add_mutually_exclusive_group()
    phase.add_argument("--prepare-reboot", type=Path)
    phase.add_argument("--resume-reboot", type=Path)
    args = parser.parse_args()
    fixtures = args.fixtures.resolve(strict=True)
    work = Path(tempfile.mkdtemp(prefix="openbsd-isolation.", dir="/var/tmp"))
    work.chmod(0o755)
    print("Guest isolation logs: " + str(work), flush=True)
    # Keep the legacy command name: Nix dispatches these symlinks by argv[0].
    nix = sandbox.executable("nix-build").with_name("nix-build")
    daemon_binary = nix.parent / "nix-daemon"
    version = subprocess.check_output([nix.parent / "nix", "--version"], text=True).strip()
    expected = subprocess.check_output([fixtures / "nix/bin/nix", "--version"], text=True).strip()
    assert version == expected, (version, expected)
    outside = work / "outside/readable"
    outside.parent.mkdir(mode=0o755)
    outside.write_text("public isolation fixture\n")
    outside.chmod(0o644)
    unknown = work / "undeclared"
    unknown.write_text("undeclared store input\n")
    undeclared = subprocess.check_output(["nix-store", "--add", unknown], text=True).strip()
    ifconfig = str(fixtures / "ifconfig/bin/ifconfig")
    probe = fixtures / "probe/bin/exec-probe"
    results = {"nix": version, "binary": str(nix.parent / "nix"), "defaultSandbox": False}
    payload = b"fixed-output isolation fixture\n"
    daemon = None
    daemons = ExitStack()
    clients = []
    env = sandbox.client_env(work)

    def command(argv, **kwargs):
        return subprocess.run(
            list(map(str, argv)),
            env=env,
            capture_output=True,
            text=True,
            timeout=kwargs.pop("timeout", 600),
            check=kwargs.pop("check", False),
            **kwargs,
        )

    def record(name):
        results[name] = "passed"
        (work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
        print("PASS " + name, flush=True)

    clean_domains = partial(sandbox.clean_domains, fixtures)
    stop_daemon = daemons.close

    def start_daemon(domains=sandbox.DOMAIN_LIST, features="", inherited_limits=None):
        nonlocal daemon
        stop_daemon()

        options = sandbox.sandbox_options(2, domains) + [
            "--option",
            "system-features",
            features,
            "--option",
            "hashed-mirrors",
            "",
        ]
        daemon = daemons.enter_context(
            sandbox.private_daemon(
                daemon_binary,
                env,
                work / ("daemon-" + secrets.token_hex(4) + ".log"),
                options,
                limits=inherited_limits,
            )
        )

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def log_message(self, format, *_):
            pass

    class IPv6Server(ThreadingHTTPServer):
        address_family = socket.AF_INET6

    servers = [ThreadingHTTPServer(("127.0.0.1", 0), Handler), IPv6Server(("::1", 0), Handler)]
    threads = [threading.Thread(target=server.serve_forever, daemon=True) for server in servers]
    ports = [server.server_port for server in servers]

    def build_args(kind="checks", mode=None, regular=False, url="", spec=None, extra=()):
        # A build resumed after reboot cannot depend on the old HTTP listeners.
        argv = sandbox.build_command(
            nix,
            fixtures,
            cores=2,
            kind=kind,
            outside=outside,
            undeclared=undeclared,
            ports=json.dumps([] if args.prepare_reboot else ports),
            url=url,
            hash=hashlib.sha256(payload).hexdigest(),
        )
        if spec is not None:
            argv.extend(["--argstr", "probeSpec", json.dumps(spec)])
        argv.extend(extra)
        if mode is not None:
            argv += ["--option", "sandbox", mode]
        return sandbox.as_user(argv, env) if regular else argv

    def run_build(name, **kwargs):
        result = command(build_args(**kwargs))
        (work / (name + ".log")).write_text(result.stdout + result.stderr)
        return result

    def build(name, **kwargs):
        result = run_build(name, **kwargs)
        assert result.returncode == 0, (name, result.returncode, result.stderr[-6000:])
        output = Path(result.stdout.strip().splitlines()[-1])
        assert command(["nix-store", "--check-validity", output]).returncode == 0
        return output

    def failed_build(name, **kwargs):
        result = run_build(name, **kwargs)
        assert result.returncode != 0, (name, "unexpected success", result.stderr[-6000:])
        return result.stderr

    def rejected(name, message, **kwargs):
        error = failed_build(name, **kwargs)
        assert message in error and "ISOLATION_BUILDER_STARTED" not in error, error

    def check_ipc_removed(metadata):
        command([probe, "ipc-removed", *map(str, metadata["ipc"])], check=True)

    @contextmanager
    def held_build(kind="hold", *, argv=None, **kwargs):
        log = work / ("held-" + secrets.token_hex(4) + ".log")
        with log.open("w") as stream:
            client = subprocess.Popen(
                argv if argv is not None else build_args(kind=kind, **kwargs),
                stdout=stream,
                stderr=subprocess.STDOUT,
                env=env,
            )
        clients.append(client)
        try:
            for _ in range(1200):
                text = log.read_text()
                match = re.search(r"SANDBOX_METADATA (.+)", text)
                if match:
                    yield client, json.loads(match.group(1)), log
                    break
                assert client.poll() is None, text[-6000:]
                time.sleep(0.1)
            else:
                raise AssertionError("builder did not start: " + log.read_text()[-6000:])
        finally:
            if client.poll() is None:
                client.send_signal(signal.SIGINT)
            client.wait(timeout=30)
            clients.remove(client)

    def user_processes(uid):
        result = command(["ps", "-U", str(uid), "-o", "pid=,stat="])
        return [line for line in result.stdout.splitlines() if "Z" not in line]

    def kill_worker(client, metadata):
        worker = metadata["pid"]
        while True:
            parent, uid = map(int, command(["ps", "-p", str(worker), "-o", "ppid=,uid="]).stdout.split())
            if uid == 0:
                break
            worker = parent
        assert daemon is not None and worker != daemon.pid
        os.kill(worker, signal.SIGKILL)
        assert client.wait(timeout=30) != 0

    @contextmanager
    def prefer_build_user(uid):
        config = Path("/etc/group")
        original = config.read_text()
        lines = original.splitlines()
        for index, line in enumerate(lines):
            fields = line.split(":")
            if fields[0] == "nixbld":
                names = fields[3].split(",")
                names.sort(key=lambda name: pwd.getpwnam(name).pw_uid != uid)
                fields[3] = ",".join(names)
                lines[index] = ":".join(fields)
        try:
            config.write_text("\n".join(lines) + "\n")
            yield
        finally:
            config.write_text(original)

    @contextmanager
    def one_build_user():
        # Recovery belongs to the next holder of the abandoned UID's lock,
        # not necessarily the next build. Reserve the other users using the
        # same flock protocol as Nix's SimpleUserLock.
        users = grp.getgrnam("nixbld").gr_mem
        assert users
        with ExitStack() as locks:
            selected = None
            for name in users:
                uid = pwd.getpwnam(name).pw_uid
                path = Path(os.environ.get("NIX_STATE_DIR", "/nix/var/nix")) / "userpool" / str(uid)
                lock = locks.enter_context(path.open("a+b"))
                deadline = time.monotonic() + 30
                while True:
                    try:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        break
                    except BlockingIOError:
                        assert time.monotonic() < deadline, "build-user lock still held: " + name
                        time.sleep(0.1)
                if selected is None:
                    selected = uid, lock
            assert selected is not None
            uid, lock = selected
            fcntl.flock(lock, fcntl.LOCK_UN)
            yield uid

    @contextmanager
    def build_class(capabilities):
        stop_daemon()
        config = Path("/etc/login.conf")
        original = config.read_text()

        def install(text):
            config.write_text(text)
            command([fixtures / "cap_mkdb/bin/cap_mkdb", config], check=True)

        lines = [line for line in original.splitlines() if "nixbld" not in line.split(":", 1)[0].split("|")]
        assert len(lines) < len(original.splitlines()), "missing nixbld login class"
        if capabilities is not None:
            lines.insert(0, "nixbld:" + capabilities)
        try:
            install("\n".join(lines) + "\n")
            yield
        finally:
            stop_daemon()
            install(original)

    @contextmanager
    def primary_group(name, gid):
        # Rebuild both native password databases; changing the text file alone
        # would leave getpwnam(3) using the old credentials.
        stop_daemon()
        passwd = Path("/etc/master.passwd")
        original = passwd.read_text()

        def install(text):
            temporary = Path("/etc/nix-isolation-passwd-" + secrets.token_hex(8))
            try:
                with os.fdopen(os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as stream:
                    stream.write(text)
                command([fixtures / "pwd_mkdb/bin/pwd_mkdb", "-p", temporary], check=True)
            finally:
                temporary.unlink(missing_ok=True)

        entries = [line.split(":") for line in original.splitlines()]
        for entry in entries:
            if entry[0] == name:
                entry[3] = str(gid)
        try:
            install("".join(":".join(entry) + "\n" for entry in entries))
            yield
        finally:
            stop_daemon()
            install(original)

    def other_builder(uid):
        return next(user for name in grp.getgrnam("nixbld").gr_mem if (user := pwd.getpwnam(name)).pw_uid != uid)

    def abandon_build(flag, fixed):
        argv = build_args(kind="flagged-hold", spec={"flag": flag}, extra=["--arg", "fixedOutput", json.dumps(fixed)])
        with held_build(argv=argv) as (client, metadata, log):
            assert (metadata["domain"] == 0) == fixed
            drv = re.search(r"building '([^']+\.drv)'", log.read_text())
            assert drv, log.read_text()
            output = command(["nix-store", "--query", "--outputs", drv.group(1)], check=True).stdout.strip()
            parent = Path(drv.group(1) + ".chroot")
            assert file_flags(parent / "root/build/flagged") & getattr(stat, flag)
            kill_worker(client, metadata)
            assert user_processes(metadata["uid"])
        return {
            "argv": argv,
            "metadata": metadata,
            "parent": str(parent),
            "directories": [str(parent / "root/build"), str(parent / ("root" + output))],
            "flag": flag,
            "fixed": fixed,
        }

    def recover_build(case, preferred):
        abandoned = case["metadata"]
        with prefer_build_user(preferred), held_build(argv=case["argv"]) as (_, recovered, _):
            assert recovered["uid"] == preferred, (abandoned, recovered)
            assert (recovered["domain"] == 0) == case["fixed"]
            if preferred != abandoned["uid"] and not args.resume_reboot:
                assert not user_processes(abandoned["uid"])
                check_ipc_removed(abandoned)
        # A cancelled client can exit before its worker finishes cleanup.
        deadline = time.monotonic() + 30
        while Path(case["parent"]).exists() or user_processes(preferred):
            assert time.monotonic() < deadline, case
            time.sleep(0.1)
        assert not user_processes(abandoned["uid"]) and not user_processes(preferred)
        check_ipc_removed(recovered)

    def prepare_reboot():
        users = [pwd.getpwnam(name).pw_uid for name in grp.getgrnam("nixbld").gr_mem]
        cases = []
        for uid, (fixed, flag) in zip(
            users, [(False, "UF_IMMUTABLE"), (False, "UF_APPEND"), (True, "UF_IMMUTABLE"), (True, "UF_APPEND")]
        ):
            with prefer_build_user(uid):
                case = abandon_build(flag, fixed)
                assert case["metadata"]["uid"] == uid
                cases.append(case)
        assert len(cases) == 4, "reboot tests need four dedicated build users"
        for case in cases:
            check_abandoned_flags(case)
            assert user_processes(case["metadata"]["uid"])
        args.prepare_reboot.write_text(json.dumps(cases, indent=2) + "\n")
        print("ISOLATION_REBOOT_READY", flush=True)

    def check_abandoned_flags(case):
        flag = getattr(stat, case["flag"])
        for directory in map(Path, case["directories"]):
            for path in [directory, directory / "flagged"]:
                assert path.stat().st_uid == case["metadata"]["uid"] and file_flags(path) & flag, path
            assert (directory / "flagged").read_text() == "abandoned flagged fixture\n"

    def resume_reboot():
        cases = json.loads(args.resume_reboot.read_text())
        assert len(cases) == 4
        for case in cases:
            check_abandoned_flags(case)
            assert not user_processes(case["metadata"]["uid"])
            check_ipc_removed(case["metadata"])
        for case in cases:
            old_uid = case["metadata"]["uid"]
            preferred = other_builder(old_uid).pw_uid if case["flag"] == "UF_APPEND" else old_uid
            recover_build(case, preferred)
            clean_domains()
        record("flaggedOrdinaryAndFixedOutputRootsRecoverAfterReboot")
        results["result"] = "passed"
        print("ISOLATION_REBOOT_RESULT " + json.dumps(results), flush=True)
        print("ISOLATION_REBOOT_PASS", flush=True)

    def check_ordinary_builds(pfctl):
        build("pf-disabled-sandbox")
        rules = work / "unrelated-pf.conf"
        rules.write_text("set skip on lo0\npass all no state\n")
        pfctl("-nf", rules)
        try:
            pfctl("-f", rules)
            pfctl("-e")
            build("unrelated-pf-sandbox")
        finally:
            pfctl("-d")
            pfctl("-f", "/etc/pf.conf")
        clean_domains()
        record("sandboxWorksWithDisabledOrUnrelatedPF")
        output = build("unsandboxed-control", kind="control", mode="false")
        lines = output.read_text().splitlines()
        assert lines[0] == "public isolation fixture" and int(lines[1]) != 0
        assert int(lines[2]) == grp.getgrnam("nixbld").gr_gid
        record("unsandboxedControlReadsOutside")
        for mode in ["true", "relaxed"]:
            output = build("sandbox-" + mode, mode=mode)
            metadata = json.loads(output.read_text())
            assert metadata["domain"] in sandbox.DOMAINS and not user_processes(metadata["uid"])
            clean_domains()
        build("regular-user-sandbox", regular=True)
        error = failed_build("untrusted-disable-sandbox", kind="control", mode="false", regular=True)
        assert "sandbox" in error and "ISOLATION_BUILDER_STARTED" in error
        record("daemonFilesystemNetworkIdentityAndPrivateLoopback")
        record("untrustedClientCannotDisableSandbox")
        output = build("native-consumers", kind="consumers", regular=True)
        assert (output / "result").read_text() == "NATIVE_CONSUMERS_PASS\n"
        clean_domains()
        record("sandboxedCCppGoAndCgoThroughRegularUserDaemon")

        output = build("inherited-exec-policies", kind="exec-policies", regular=True)
        policy_results = json.loads((output / "results.json").read_text())
        assert len(policy_results) == 22, policy_results
        clean_domains()
        record("inheritedPledgeUnveilAndNativeToolCompatibility")

    def check_resource_limits():
        limits = json.loads(build("default-resource-limits", kind="limits", regular=True).read_text())
        assert limits["nproc"] == [512, 1024] and limits["nofile"] == [512, 1024], limits
        caps = (
            "maxproc-cur=24:maxproc-max=32:openfiles-cur=48:openfiles-max=64:datasize-cur=1G:datasize-max=2G:tc=default"
        )
        expected = {"nproc": [24, 32], "nofile": [48, 64], "data": [1 << 30, 2 << 30]}
        precedence = (
            "maxproc=32:maxproc-cur=24:maxproc-max=24:"
            "openfiles=64:openfiles-cur=48:openfiles-max=48:"
            "datasize=2G:datasize-cur=1G:datasize-max=1G:tc=default"
        )
        for settings, limits in [
            (caps, expected),
            (precedence, {"nproc": [32, 32], "nofile": [64, 64], "data": [2 << 30, 2 << 30]}),
        ]:
            with build_class(settings):
                start_daemon()
                actual = json.loads(build("class-precedence", kind="limits", regular=True).read_text())
                assert actual == limits, actual
        record("nativeLoginClassLimitsAndCapabilityPrecedence")

        with build_class(caps):
            start_daemon()
            for kind, field, error in [
                ("limit-processes", "processExhaustion", "EAGAIN"),
                ("limit-fds", "descriptorExhaustion", "EMFILE"),
                ("limit-data", "dataExhaustion", "ENOMEM"),
            ]:
                metadata = json.loads(build(kind, kind=kind, regular=True, spec=expected).read_text())
                assert metadata[field] == error and not user_processes(metadata["uid"]), metadata
                clean_domains()
            with held_build(kind="limit-hold", spec=expected) as (_, metadata, _):
                assert metadata["processExhaustion"] == "EAGAIN"
                assert metadata["descriptorExhaustion"] == "EMFILE"
            clean_domains()
            assert not user_processes(metadata["uid"])
            check_ipc_removed(metadata)
        record("hardResourceCeilingsExhaustionAndCancellationCleanup")

        start_daemon(
            inherited_limits={
                resource.RLIMIT_NPROC: (64, 64),
                resource.RLIMIT_NOFILE: (128, 128),
                resource.RLIMIT_DATA: (1 << 30, 1 << 30),
            }
        )
        actual = json.loads(build("inherited-hard-limits", kind="limits", regular=True).read_text())
        assert actual == {"nproc": [64, 64], "nofile": [128, 128], "data": [1 << 30, 1 << 30]}, actual
        record("buildUserClassCannotRelaxInheritedHardLimits")

        for caps, message in [
            ("maxproc=invalid:tc=default", "invalid resource limit"),
            ("openfiles-cur=64:openfiles-max=32:tc=default", "exceeds its maximum"),
            ("datasize=invalid:tc=default", "invalid resource limit"),
            (None, "cannot load login class"),
        ]:
            with build_class(caps):
                start_daemon()
                rejected("invalid-resource-class", message)
        record("invalidOrMissingResourceClassRejectsBeforeBuilder")

        with build_class(
            "maxproc-cur=512:maxproc-max=1024:openfiles-cur=512:openfiles-max=1024:datasize=2G:tc=default"
        ):
            start_daemon()
            output = build("memory-limited-native-consumers", kind="consumers", regular=True)
            assert (output / "result").read_text() == "NATIVE_CONSUMERS_PASS\n"
            clean_domains()
        start_daemon()
        record("sandboxedNativeConsumersWithFiniteDataLimit")

    def check_fixed_outputs_and_mappings():
        for address, port in zip(["127.0.0.1", "[::1]"], ports):
            url = f"http://{address}:{port}/"
            for kind in ["fetch", "builtin-fetch"]:
                output = build(kind + "-" + str(port), kind=kind, url=url)
                assert output.read_bytes() == payload
        clean_domains()
        record("fixedOutputFilesystemIsolationAndBothIpVersions")
        no_chroot = ["--arg", "noChroot", "true"]
        rejected("strict-noChroot", "'__noChroot' set", kind="control", extra=no_chroot)
        build("relaxed-noChroot", kind="control", extra=no_chroot, mode="relaxed")
        record("existingStrictAndRelaxedPolicy")

        arguments = build_args(kind="stable")
        initial = command(arguments)
        assert initial.returncode == 0, initial.stderr
        checked = command(arguments + ["--check"])
        (work / "check-mode.log").write_text(checked.stdout + checked.stderr)
        assert checked.returncode == 0, checked.stderr
        clean_domains()
        record("outputRegistrationAndCheckMode")
        build("mapped-host-snapshot", extra=["--option", "extra-sandbox-paths", "/declared-host=" + str(outside)])
        build(
            "optional-missing-mapping", extra=["--option", "extra-sandbox-paths", "/optional=/no-such-sandbox-fixture?"]
        )
        source_parent = work / "source-parent"
        source_parent.symlink_to(outside.parent)
        rejected(
            "mapping-source-parent-symlink",
            "symlink",
            extra=["--option", "extra-sandbox-paths", "/declared-host=" + str(source_parent / outside.name)],
        )
        escaped = work / "mapped-link"
        escaped.symlink_to(outside.parent)
        rejected(
            "mapping-symlink-escape",
            "sandbox mapping parent",
            extra=["--option", "extra-sandbox-paths", "/mapped=" + str(escaped) + " /mapped/file=" + str(outside)],
        )
        clean_domains()
        record("readOnlyHostMappingsAndSymlinkTraversalRejection")
        for feature in ["recursive-nix", "uid-range"]:
            # Admit the request at the scheduler so the backend rejects it.
            start_daemon(features=feature)
            rejected(
                "unsupported-" + feature,
                feature + " is not supported by the OpenBSD sandbox",
                extra=["--arg", "requiredFeatures", json.dumps([feature])],
            )
        record("unsupportedRecursiveNixAndUidRangeRejectBeforeBuilder")

    def check_routing_pool():
        for domains in ["", "0201", "0", "256", "201 invalid"]:
            start_daemon(domains)
            rejected(
                "bad-pool-" + domains.replace(" ", "-"),
                "sandbox-rdomains",
                extra=["--option", "sandbox-fallback", "true"],
            )
            clean_domains()
        record("invalidOrMissingPoolFailsClosedEvenWithFallback")
        start_daemon("201")
        subprocess.run([ifconfig, "lo201", "create"], check=True)
        try:
            rejected("administrator-interface", "no reserved routing domain available")
            assert command([ifconfig, "lo201"]).returncode == 0
        finally:
            subprocess.run([ifconfig, "lo201", "destroy"], check=True)
        record("administratorInterfacesArePreserved")
        with held_build() as (_, first, _):
            rejected("pool-exhausted", "no reserved routing domain available")
        clean_domains()
        assert not user_processes(first["uid"])
        with held_build(extra=["--debug"]) as (_, first, _):
            pass
        clean_domains()
        assert not user_processes(first["uid"])
        record("poolExhaustionAndCancellationCleanup")
        start_daemon()
        with held_build() as (_, first, _):
            second = json.loads(build("concurrent").read_text())
            assert first["domain"] != second["domain"] and first["uid"] != second["uid"]
        clean_domains()
        record("concurrentBuildsHaveSeparateUsersAndDomains")

    def check_worker_recovery():
        # Killing a daemon worker bypasses normal cleanup. The next holder of
        # its build-user lock must kill all old processes before reclaiming loN.
        with one_build_user() as uid, held_build() as (client, abandoned, _):
            assert abandoned["uid"] == uid
            kill_worker(client, abandoned)
            assert command([ifconfig, "lo" + str(abandoned["domain"])]).returncode == 0
            recovered = json.loads(build("abandoned-worker-recovery").read_text())
            assert recovered["uid"] == abandoned["uid"]
            assert recovered["domain"] == abandoned["domain"]
            assert not user_processes(abandoned["uid"])
        clean_domains()
        record("abruptWorkerDeathRetainsDomainUntilUserRecovery")

        for flag, restart, different_user, fixed in [
            ("UF_IMMUTABLE", False, False, False),
            ("UF_APPEND", False, False, False),
            ("UF_IMMUTABLE", False, True, False),
            ("UF_APPEND", True, True, False),
            ("UF_IMMUTABLE", False, False, True),
            ("UF_APPEND", True, True, True),
        ]:
            case = abandon_build(flag, fixed)
            abandoned = case["metadata"]
            if restart:
                assert daemon is not None
                daemon.kill()
                daemon.wait(timeout=30)
                start_daemon()
            preferred = abandoned["uid"]
            if different_user:
                preferred = other_builder(abandoned["uid"]).pw_uid
                path = Path(os.environ.get("NIX_STATE_DIR", "/nix/var/nix")) / "userpool" / str(abandoned["uid"])
                with path.open("a+b") as lock, prefer_build_user(preferred):
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    error = command(case["argv"])
                    assert error.returncode != 0 and "is busy; retry building" in error.stderr, error.stderr
                    check_abandoned_flags(case)
                    assert user_processes(abandoned["uid"])
                    command([probe, "ipc-verify", "host", *map(str, abandoned["ipc"])], check=True)
            assert (preferred != abandoned["uid"]) == different_user
            recover_build(case, preferred)
            # A different abandoned UID keeps its tagged domain until that UID
            # is reused, independently of filesystem recovery for this derivation.
            if different_user and not fixed:
                with prefer_build_user(abandoned["uid"]):
                    build("reclaim-abandoned-domain")
            clean_domains()
        record("flaggedRootsRecoverAfterWorkerDeathAndDaemonRestart")
        record("flaggedFixedOutputRootsRecoverWithoutPrivateRoutingDomains")

    def check_cleanup():
        metadata = json.loads(build("ipc-cleanup", kind="ipc").read_text())
        check_ipc_removed(metadata)
        clean_domains()
        record("buildUserSysVIPCCleanup")

        metadata = json.loads(build("detached-child", kind="detach").read_text())
        assert not user_processes(metadata["uid"])
        clean_domains()
        error = failed_build("failed-build", kind="failure", extra=["--keep-failed"])
        assert "exit code 42" in error
        kept = re.search(r"keeping build directory ([\"'])(.*?)\1", error)
        assert kept and (Path(kept.group(2)) / "kept").read_text() == "kept failure\n", error
        clean_domains()
        victim = work / "keep-failed-private"
        victim.write_text("private cleanup fixture\n")
        victim.chmod(0o600)
        for replacement in ["symlink", "directory", "missing"]:
            error = failed_build(
                "replaced-build-dir-" + replacement,
                kind="replace-build-dir",
                spec={"replacement": replacement, "target": str(victim)},
                extra=[
                    "--keep-failed",
                    "--option",
                    "sandbox-build-dir",
                    "/tmp/nix-build",
                ],
            )
            assert "FAILED_BUILD_DIRECTORY_REPLACED" in error, error
            assert "it was removed or replaced" in error, error
            assert victim.stat().st_mode & 0o7777 == 0o600
            assert victim.read_text() == "private cleanup fixture\n"
            assert "note: keeping build directory" not in error, error
            clean_domains()
        record("replacedFailedBuildDirectoriesAreDiscarded")
        for flag in ["UF_IMMUTABLE", "UF_APPEND"]:
            output = build("flagged-output-" + flag, kind="file-flags", spec={"flag": flag, "fail": False})
            assert file_flags(output) == 0 and file_flags(output / "flagged") == 0
            assert (output / "flagged").read_text() == "flagged fixture\n"
            for keep in [False, True]:
                error = failed_build(
                    "flagged-failure-" + flag + str(keep),
                    kind="file-flags",
                    spec={"flag": flag, "fail": True},
                    extra=["--keep-failed"] if keep else [],
                )
                assert "BUILD_FILE_FLAGS_SET" in error and "exit code 42" in error, error
                drv = re.search(r"building '([^']+\.drv)'", error)
                assert drv and not Path(drv.group(1) + ".chroot").exists(), error
                if keep:
                    kept = re.search(r"keeping build directory ([\"'])(.*?)\1", error)
                    assert kept, error
                    directory = Path(kept.group(2))
                    assert file_flags(directory) == 0 and file_flags(directory / "flagged") == 0
                    assert (directory / "flagged").read_text() == "flagged fixture\n"
                clean_domains()
        record("BuildFileFlagsDoNotPreventOutputOrFailureCleanup")
        error = failed_build("timeout", kind="timeout", extra=["--timeout", "5"])
        assert "timed out" in error
        match = re.search(r"SANDBOX_METADATA (.+)", error)
        assert match is not None, error
        metadata = json.loads(match.group(1))
        assert not user_processes(metadata["uid"])
        clean_domains()
        record("DetachedChildFailureKeepFailedAndTimeoutCleanup")

    def check_ipc_and_groups():
        output = build("inherited-descriptor-audit", kind="fd-audit", regular=True)
        assert output.read_text() == "FD_AUDIT_PASS\n"
        ipc = {}
        try:
            for name, mode, gid in [
                ("private", "600", 0),
                ("public", "666", 0),
                ("group", "660", grp.getgrnam("nixbld").gr_gid),
            ]:
                ipc[name] = json.loads(command([probe, "ipc-fixture", mode, str(gid)], check=True).stdout)
            token = secrets.token_hex(16)
            spec = ipc | {"hostPid": os.getpid(), "token": token}
            with held_build(kind="boundaries", spec=spec) as (_, metadata, _):
                code = f"""import ctypes, errno, os, socket
library = ctypes.CDLL(None, use_errno=True)
assert os.getuid() != 0 and library.getrtable() == 0
assert library.setrtable({metadata["domain"]}) == 0
for family, address, port in zip([socket.AF_INET, socket.AF_INET6], ['127.0.0.1', '::1'], {metadata["listenerPorts"]!r}):
    with socket.socket(family, socket.SOCK_STREAM) as connection:
        connection.settimeout(5)
        connection.connect((address, port))
assert library.setrtable(0) == -1 and ctypes.get_errno() == errno.EPERM
print('DOMAIN_ZERO_JOIN_PASS')
"""
                joined = command(
                    ["su", "-l", "bestie", "-c", shlex.join([str(fixtures / "python3/bin/python3"), "-B", "-c", code])]
                )
                (work / "domain-zero-join.log").write_text(joined.stdout + joined.stderr)
                assert joined.returncode == 0 and "DOMAIN_ZERO_JOIN_PASS" in joined.stdout, joined.stderr
                results["boundaryLimits"] = metadata["boundaries"] | {
                    "domainZeroHostCanJoin": True,
                    "domainZeroHostConnectionsDenied": False,
                    "inheritedFds": [],
                }
            clean_domains()
            check_ipc_removed(metadata)
            for name, identifiers in ipc.items():
                command(
                    [probe, "ipc-verify", "builder" if name == "public" else "host", *map(str, identifiers)], check=True
                )
            record("sharedProcessAndIpcPermissionsAndNoInheritedDescriptors")
            record("domainZeroHostCanReachPrivateLoopback")
        finally:
            for identifiers in ipc.values():
                command([probe, "ipc-destroy", *map(str, identifiers)], check=True)

        with held_build(kind="ipc-owner") as (_, owner, _):
            peer = json.loads(
                build(
                    "cross-build-group-ipc",
                    kind="ipc-peer",
                    regular=True,
                    spec=owner["ipc"],
                ).read_text()
            )
            assert peer["uid"] != owner["uid"] and peer["gid"] != owner["gid"]
            assert peer["gid"] == pwd.getpwuid(peer["uid"]).pw_gid
            assert owner["gid"] == pwd.getpwuid(owner["uid"]).pw_gid
            assert peer["gid"] != grp.getgrnam("nixbld").gr_gid
            command([probe, "ipc-verify", "host", *map(str, owner["ipc"])], check=True)
        clean_domains()
        command([probe, "ipc-removed", *map(str, owner["ipc"])], check=True)
        record("concurrentBuildsCannotAccessEachOthersGroupIpc")

        with one_build_user() as uid:
            account = pwd.getpwuid(uid)
            other = other_builder(uid)
            for gid, message in [
                (0, "needs a non-root primary group"),
                (grp.getgrnam("nixbld").gr_gid, "needs a non-root primary group"),
                (other.pw_gid, "share primary group"),
            ]:
                with primary_group(account.pw_name, gid):
                    start_daemon()
                    rejected("invalid-primary-group-" + str(gid), message)
        start_daemon()
        record("rootSharedAndDuplicatePrimaryGroupsRejectBeforeBuilder")

    def check_cancellation_and_restart():
        start_daemon("201")
        with one_build_user() as uid:
            for attempt in range(4):
                with held_build(kind="storm", extra=["--debug"] if attempt % 2 else []) as (_, metadata, _):
                    assert metadata["uid"] == uid and metadata["domain"] == 201
                    assert len(metadata["children"]) == 8
                clean_domains()
                assert not user_processes(uid)
                check_ipc_removed(metadata)
        record("repeatedCancellationOfDetachedDescendantsAndIpc")
        start_daemon()
        build("daemon-restart", regular=True)
        clean_domains()
        record("daemonRestart")

    def stop_clients():
        for client in clients:
            client.send_signal(signal.SIGINT)
            client.wait(timeout=30)

    clean_domains()
    with ExitStack() as stack:
        for server, thread in zip(servers, threads, strict=True):
            thread.start()
            stack.callback(thread.join)
            stack.callback(server.server_close)
            stack.callback(server.shutdown)
        stack.enter_context(sandbox.stopped_system_daemon())
        pfctl = stack.enter_context(sandbox.pf_disabled(fixtures / "pfctl/bin/pfctl"))
        stack.enter_context(daemons)
        stack.callback(stop_clients)
        if args.prepare_reboot or args.resume_reboot:
            start_daemon()
            if args.prepare_reboot:
                prepare_reboot()
            else:
                resume_reboot()
            return
        run_helpers(fixtures, record)
        start_daemon()
        check_ordinary_builds(pfctl)
        check_resource_limits()
        check_fixed_outputs_and_mappings()
        check_routing_pool()
        check_worker_recovery()
        check_cleanup()
        check_ipc_and_groups()
        check_cancellation_and_restart()
        assert outside.read_text() == "public isolation fixture\n"
        assert not Path(str(outside) + "-write").exists()
        assert Path(undeclared).read_text() == "undeclared store input\n"
        assert (fixtures / "input").read_text() == "declared input\n"
        results["result"] = "passed"
        print("ISOLATION_RESULT " + json.dumps(results), flush=True)
        print("ISOLATION_RUNTIME_PASS", flush=True)


if __name__ == "__main__":
    main()
