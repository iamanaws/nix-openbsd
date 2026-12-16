"""Run the real rebuild scripts against a private filesystem for each test."""

import json
import os
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

PACKAGE = Path(__file__).parents[2] / "pkgs/openbsd/nixos-rebuild"


def find_bash() -> str:
    path = shutil.which("bash")
    if path is None:
        raise FileNotFoundError("bash")
    return path


BASH = find_bash()


def write_script(path, body):
    path.write_text(f"#!{BASH}\n{body}\n")
    path.chmod(0o755)


def write_metadata(system, *, boot, **settings):
    (system / "openbsd-system.json").write_text(json.dumps({"version": 1, "boot": boot, **settings}))


class RebuildTestCase(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = os.environ | {
            "HOME": str(self.root),
            "TMPDIR": str(self.root),
            "PATH": f"{self.bin}:{os.environ['PATH']}",
        }
        self.profile = self.root / "nix/var/nix/profiles/system"
        self.rebuild = self.root / "nixos-rebuild"
        self.render_rebuild()

    def relocate(self, name):
        return re.sub(
            r"(?<![\w/])/(?:nix|boot|run|var)\b",
            lambda match: str(self.root) + match[0],
            (PACKAGE / name).read_text(),
        ).replace("@runtimeShell@", BASH)

    def render_rebuild(self, host_system="x86_64-linux"):
        self.rebuild.write_text(
            self.relocate("nixos-rebuild.sh")
            .replace("@path@", shlex.quote(str(self.bin)))
            .replace("@hostSystem@", host_system)
            .replace("@installerExpression@", "/project/installer")
            .replace("@systemExpression@", "/project/default.nix")
        )

    def executable(self, name, body):
        write_script(self.bin / name, "set -eu\n" + body)

    def system(self, name):
        path = self.root / "nix/store" / name
        (path / "bin").mkdir(parents=True)
        (path / "system").write_text("x86_64-openbsd")
        (path / "openbsd-version").write_text("8.0")
        (path / "kernel").touch()
        (path / "bin/activate-init-native").touch(mode=0o755)
        return path

    def invoke(self, *args, **env):
        return subprocess.run(
            [BASH, self.rebuild, *args],
            cwd=self.root,
            env=self.env | env,
            capture_output=True,
            text=True,
            check=False,
        )


class GenerationTestCase(RebuildTestCase):
    def setUp(self):
        super().setUp()
        for directory in ("nix/var/nix/profiles", "boot/nixos", "run"):
            (self.root / directory).mkdir(parents=True)
        self.a = self.system("a")
        self.b = self.system("b")
        for system in (self.a, self.b):
            (system / "bin/switch-to-configuration").symlink_to(self.root / "activation")
        self.profile.with_name("system-1-link").symlink_to(self.a)
        self.profile.symlink_to("system-1-link")
        self.current = self.root / "run/current-system"
        self.booted = self.root / "run/booted-system"
        self.current.symlink_to(self.a)
        self.booted.symlink_to(self.a)
        self.default = self.root / "boot/nixos/default.conf"
        self.default.write_text(f"set image {self.a}/kernel\n")
        live = self.root / "live.sh"
        live.write_text(self.relocate("live.sh"))
        state = self.root / "runtime-state.sh"
        state.write_text(self.relocate("runtime-state.sh"))
        self.script = self.root / "activation"
        self.script.write_text(
            self.relocate("generation-manager.sh")
            .replace("@live@", shlex.quote(str(live)))
            .replace("@runtimeState@", shlex.quote(str(state)))
            .replace("@path@", '"$PATH"')
        )
        self.script.chmod(0o755)
        self.executable("id", "echo 0")
        self.executable("sync", ":")
        self.executable(
            "nix-store",
            """
case "$1" in
    --query) echo "$3" ;;
    --add-root) ln -s "$4" "$2" ;;
esac
""",
        )
        self.executable(
            "nix-env",
            """
profile=$2; action=$3; value=${4:-}
if test "$action" = --set; then
    test "$(readlink -f "$profile")" != "$value" || exit 0
    number=1
    while test -e "$profile-$number-link"; do number=$((number + 1)); done
    ln -s "$value" "$profile-$number-link"
elif test "$action" = --list-generations; then
    for link in "$profile"-*-link; do
        number=${link#"$profile"-}; number=${number%-link}
        current=
        if test "$(readlink "$profile")" = "system-$number-link"; then current='(current)'; fi
        echo "$number 2000-01-01 00:00:00 $current"
    done
    exit
elif test "$action" = --switch-generation; then
    number=$value
    test -e "$profile-$number-link"
else
    exit 1
fi
ln -sfn "system-$number-link" "$profile"
""",
        )

    def run_rebuild(self, *args, success=True):
        result = self.invoke(*args)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result
