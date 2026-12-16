"""Rebuild Nix inside isolation, then exercise the rebuilt CLI and daemon."""

import json
import os
import shlex
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import read_result
from isolation import sandbox
from sandbox_builds import build_packages


def main():
    fixtures = Path(sys.argv[1]).resolve(strict=True)
    timeout = int(sys.argv[2])
    source = (fixtures / "source").resolve(strict=True)
    results = build_packages(fixtures, timeout, recipe="sandbox-nix")
    assert len(results["packages"]) == 14, results["packages"].keys()
    print("SANDBOX_NIX_BUILD_RESULT " + json.dumps(results), flush=True)
    native = Path(results["packages"]["nix"]["outputs"]["out"])
    assert native / "bin/nix" != Path(results["binary"])
    closure = set(subprocess.check_output([native / "bin/nix-store", "-qR", native], text=True).splitlines())
    baseline = json.loads(
        subprocess.check_output(
            [
                native / "bin/nix-instantiate",
                "--eval",
                "--strict",
                "--json",
                source / "tests/sandbox-nix/packages.nix",
                "--argstr",
                "flakeRef",
                source,
                "-A",
                "baselineOutputs",
            ],
            text=True,
        )
    )
    assert not closure.intersection(baseline.values()), "rebuilt Nix still uses old components"
    results["freshComponentClosure"] = "passed"
    work = Path(tempfile.mkdtemp(prefix="openbsd-self-hosted-nix.", dir="/var/tmp"))
    work.chmod(0o755)
    env = os.environ | {"PATH": str(native / "bin") + ":" + os.environ["PATH"]}

    def run(name, argv, extra=None):
        print("RUN rebuilt Nix: " + name, flush=True)
        path = work / (name + ".log")
        with path.open("w") as log:
            subprocess.run(
                list(map(str, argv)),
                env=env | (extra or {}),
                stdout=log,
                stderr=subprocess.STDOUT,
                timeout=timeout,
                check=True,
            )
        print("PASS rebuilt Nix: " + name, flush=True)
        return path

    print("Rebuilt Nix validation logs: " + str(work), flush=True)
    runtime = run("native", [fixtures / "native-tests/bin/test-openbsd-native", "--nix-checks", native])
    assert "NATIVE_NIX_RUNTIME_PASS" in runtime.read_text().splitlines()
    pty_env = {
        "NIX_OPENBSD_TEST_COREUTILS": str(fixtures / "coreutils/bin"),
        "NIX_OPENBSD_TEST_SLEEP": str(fixtures / "coreutils/bin/sleep"),
        "NIX_OPENBSD_TEST_PTY_FIXTURES": str((fixtures / "pty-fixtures").resolve(strict=True)),
    }
    # Both PTY modes select the rebuilt Nix; the user connects to its private
    # daemon rather than the reference system's daemon restored by other suites.
    os.chdir("/")
    local = run("pty-local", ["bash", fixtures / "pty-script"], pty_env | {"NIX_REMOTE": "local"})
    client = sandbox.client_env(work) | {"PATH": env["PATH"]}
    with (
        sandbox.stopped_system_daemon(),
        sandbox.private_daemon(
            native / "bin/nix-daemon",
            client,
            work / "pty-daemon.log",
        ),
    ):
        user = run(
            "pty-daemon",
            ["su", "-m", "bestie", "-c", shlex.join(["bash", str(fixtures / "pty-script")])],
            client | pty_env,
        )
    marker = "PTY terminal detection, live output, fast exits, logs and cleanup passed"
    assert marker in local.read_text() and marker in user.read_text()
    python = fixtures / "python3/bin/python3"
    isolation = run("isolation", [python, "-B", fixtures / "isolation/tests/proof.py", fixtures / "isolation"])
    package_log = run(
        "sandbox-packages",
        [python, "-B", source / "tests/sandbox-packages/proof.py", fixtures / "sandbox-packages", str(timeout)],
    )
    package_result = read_result(package_log, "SANDBOX_PACKAGES", "SANDBOX_PACKAGES_RUNTIME_PASS")
    assert package_result["binary"] == str(native / "bin/nix")
    isolation_result = read_result(isolation, "ISOLATION", "ISOLATION_RUNTIME_PASS")
    assert isolation_result["binary"] == str(native / "bin/nix")
    results.update(
        rebuiltNix=str(native),
        validationLogs=str(work),
        nativeRuntime="passed",
        ptyLocalAndDaemon="passed",
        isolation=isolation_result,
        sandboxPackages=package_result,
    )
    (work / "results.json").write_text(json.dumps(results, indent=2) + "\n")
    print("SANDBOX_NIX_RESULT " + json.dumps(results), flush=True)
    print("SANDBOX_NIX_RUNTIME_PASS", flush=True)


if __name__ == "__main__":
    main()
