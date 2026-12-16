"""Exercise prepared Nix helpers as root inside a disposable OpenBSD VM."""

import json
import os
import platform
import shlex
import subprocess
import tempfile
from pathlib import Path

USER = "nixbld1"


def policy_fixture(work, executable, fixtures):
    work.chmod(0o755)
    writable = work / "writable"
    writable.mkdir()
    writable.chmod(0o777)
    fixture = writable / "readable"
    fixture.write_text("public fixture\n")
    fixture.chmod(0o644)
    Path(str(fixture) + ".denied").write_text("not executable\n")
    Path(str(fixture) + ".format").write_text("not an executable format\n")
    Path(str(fixture) + ".interpreter").write_text("#!/no-such-interpreter\n")
    script = Path(str(fixture) + ".script")
    script.write_text(
        "#!"
        + str(fixtures / "bash/bin/bash")
        + "\nexec "
        + shlex.join([str(executable), "post-exec", str(fixture), USER, "launcher-script"])
        + "\n"
    )
    for suffix in [".format", ".interpreter", ".script"]:
        Path(str(fixture) + suffix).chmod(0o755)
    return fixture


def run_helpers(fixtures, record):
    if platform.system() != "OpenBSD" or os.geteuid() != 0:
        raise RuntimeError("run as root inside a disposable OpenBSD VM")
    for probe in json.loads((fixtures / "cases").read_text()):
        name = probe["name"]
        executable = fixtures / "helpers/bin" / name
        with tempfile.TemporaryDirectory(prefix=name + "-") as directory:
            work = Path(directory)
            fixture = policy_fixture(work, executable, fixtures) if name == "helper-policies" else None
            failed = []
            for case in probe["cases"]:
                target = fixture or work
                if name in ("build-dir-cleanup", "file-flags"):
                    target = work / case
                    target.mkdir()
                label = probe["prefix"] + case
                try:
                    result = subprocess.run(
                        [executable, case, target, USER],
                        cwd=fixture.parent if fixture else None,
                        capture_output=True,
                        text=True,
                        timeout=probe["timeout"],
                        check=False,
                    )
                    if not result.returncode:
                        print("PASS " + label, flush=True)
                        continue
                    detail = result.stderr.strip()
                except subprocess.TimeoutExpired:
                    detail = "timed out"
                failed.append(case)
                print(f"FAIL {label}: {detail}", flush=True)
            if failed:
                raise RuntimeError(f"Failed {name} probes: {', '.join(failed)}")
            record(probe["result"])
