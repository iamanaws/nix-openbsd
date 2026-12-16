"""Check that rebuilding never activates after a failed build."""

import shlex
import unittest
from pathlib import Path

from rebuild import RebuildTestCase, write_script


class RebuildTests(RebuildTestCase):
    def test_remote_activation(self):
        root = self.root
        target = root / "nix/store/test-system"
        target.mkdir(parents=True)
        link = root / "my build"
        link.symlink_to(target)
        self.env["NIX_SSHOPTS"] = "-F test-config"
        for name, body in {
            "nix": 'test "$1" = eval && echo system.drv',
            "nix-copy-closure": 'printf "%s\\n" "$@" > copied; exit "${COPY_STATUS:-0}"',
            "ssh": 'printf "%s\\n" "$@" > ssh-args; exit "${SSH_STATUS:-0}"',
            "nix-env": "touch local-profile; exit 1",
        }.items():
            self.executable(name, body)

        def run(*args, **extra):
            for name in ["copied", "ssh-args"]:
                (root / name).unlink(missing_ok=True)
            return self.invoke("--target-host", "alice@target", *args, **extra)

        def remote_args():
            *opts, command = (root / "ssh-args").read_text().splitlines()
            self.assertEqual(opts, ["-F", "test-config", "--", "alice@target"])
            return shlex.split(command)

        rebuild = str(root / "run/current-system/sw/bin/nixos-rebuild")
        self.assertEqual(run("switch", "--flake", ".#test", "--build-host", "builder", COPY_STATUS="11").returncode, 11)
        self.assertEqual((root / "copied").read_text().splitlines(), ["--to", "builder", "system.drv"])
        self.assertFalse((root / "ssh-args").exists())
        self.assertEqual(run("test", "--store-path", link, COPY_STATUS="9").returncode, 9)
        self.assertFalse((root / "ssh-args").exists())
        self.assertEqual(run("switch", "--store-path", link, "--sudo", SSH_STATUS="7").returncode, 7)
        self.assertEqual((root / "copied").read_text().splitlines(), ["--to", "alice@target", str(target)])
        self.assertEqual(remote_args(), ["doas", rebuild, "switch", "--store-path", str(target)])
        for args in [("boot", "--rollback"), ("list-generations",)]:
            self.assertEqual(run(*args).returncode, 0)
            self.assertEqual(remote_args(), [rebuild, *args])
            self.assertFalse((root / "copied").exists())
        self.assertFalse((root / "local-profile").exists())

    def test_build_and_activation(self):
        root = self.root
        target = self.system("system")
        (root / "run").mkdir()
        (root / "run/booted-system").symlink_to(target)
        (root / "boot/nixos").mkdir(parents=True)
        profile = self.profile
        profile.parent.mkdir(parents=True)
        profile.symlink_to(target)
        self.executable("id", 'echo "${TEST_UID:-0}"\n')
        self.executable(
            "nix",
            """
printf '%s\n' "$@" > build-args
test "${FAIL_BUILD:-0}" = 0
if [[ "$1" = flake && "$2" = metadata ]]; then
    printf '%s\n' '{"url":"path:/test-flake"}'
    exit 0
fi
while [[ "$1" != --out-link ]]; do shift; done
ln -sfn "$PWD/nix/store/system" "$2"
echo "$PWD/nix/store/system"
""",
        )
        (root / "bin/nix-build").symlink_to("nix")
        self.executable("nix-env", 'printf "%s\\n" "$@" > profile-args\n')
        write_script(target / "bin/switch-to-configuration", 'printf "%s\\n" "$@" > activated\n')

        captured = root / "build-args"
        activated = root / "activated"

        def run(action, *args, **extra):
            captured.unlink(missing_ok=True)
            return self.invoke(action, *(args or ["--flake", "./a directory#my-openbsd"]), **extra)

        def check_build(action, args, expected, **env):
            result = run(action, *args, **env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(activated.exists())
            self.assertEqual(captured.read_text().splitlines(), expected)
            return result

        flake_build = ["build", "--out-link", "result", "--print-out-paths"]
        check_build(
            "build",
            [],
            [*flake_build, "./a directory#nixosConfigurations.my-openbsd.config.system.build.toplevel"],
            TEST_UID="1000",
        )
        self.assertNotEqual(run("switch", FAIL_BUILD="1").returncode, 0)
        self.assertFalse(activated.exists())
        self.assertNotEqual(run("switch", TEST_UID="1000").returncode, 0)
        self.assertFalse(activated.exists())
        self.assertFalse((root / "profile-args").exists())
        (root / "result").unlink()
        self.assertEqual(run("test").returncode, 0)
        link = Path(captured.read_text().splitlines()[2])
        self.assertFalse((root / "result").exists())
        self.assertFalse(link.exists())
        self.assertEqual(activated.read_text(), "test\n")
        activated.unlink()
        config = root / "my configuration.nix"
        config.touch()
        file_args = ["--file", config.name]
        configuration = ["--argstr", "configuration", str(config)]
        file_build = ["/project/default.nix", "--out-link", "result"]
        result = check_build("build", file_args, [*file_build, *configuration], TEST_UID="1000")
        self.assertEqual(result.stdout.splitlines(), [str(target)])

        image = ["--image-variant", "raw-installer"]
        flake = ["--flake", ".#test"]
        check_build(
            "build-image",
            [*image, *file_args],
            [*file_build, "--argstr", "imageVariant", "raw-installer", *configuration],
            TEST_UID="1000",
        )
        check_build(
            "build-image",
            [*image, *flake],
            [*flake_build, ".#nixosConfigurations.test.config.system.build.images.raw-installer"],
            TEST_UID="1000",
        )

        self.render_rebuild("aarch64-darwin")
        installer = ["/project/installer", "--out-link", "result", "--argstr", "system", "aarch64-darwin"]
        check_build("build-image", [*image, *file_args], [*installer, *configuration])
        check_build(
            "build-image",
            [*image, *flake],
            [*installer, "--argstr", "hostFlake", "path:/test-flake", "--argstr", "hostName", "test"],
        )

        self.assertNotEqual(run("boot", *file_args, FAIL_BUILD="1").returncode, 0)
        self.assertFalse(activated.exists())
        self.assertEqual(run("boot", *file_args).returncode, 0)
        self.assertEqual(activated.read_text().splitlines(), ["boot", str(target)])
        self.assertEqual(
            (root / "profile-args").read_text().splitlines(), ["--profile", str(profile), "--set", str(target)]
        )

    def test_generation_commands(self):
        root = self.root

        self.executable("id", 'echo "${TEST_UID:-0}"\n')
        self.executable("nix", "touch unexpected-build; exit 1\n")
        self.executable("nix-env", 'printf "%s\\n" "$@" > profile-args; exit "${PROFILE_STATUS:-0}"\n')

        def run(*args, **extra):
            (root / "profile-args").unlink(missing_ok=True)
            return self.invoke(*args, **extra)

        (root / "boot/nixos").mkdir(parents=True)
        profile = self.profile
        for command in ("list-generations", "list"):
            self.assertEqual(run(command, TEST_UID="1000").returncode, 0)
            self.assertEqual(
                (root / "profile-args").read_text().splitlines(), ["--profile", str(profile), "--list-generations"]
            )

        for args in (["switch", "--rollback"], ["boot", "--store-path", "./system"]):
            self.assertNotEqual(run(*args, TEST_UID="1000").returncode, 0)
            self.assertFalse((root / "profile-args").exists())
        self.assertEqual(run("--rollback", "boot", PROFILE_STATUS="7").returncode, 7)
        self.assertEqual(
            (root / "profile-args").read_text().splitlines(), ["--profile", str(profile), "--list-generations"]
        )

        invalid = [
            [],
            ["rollback"],
            ["build", "--rollback"],
            ["test", "--rollback"],
            ["switch", "--rollback", "--build-host", "builder"],
            ["test", "--sudo"],
            ["list", "--target-host", "-V"],
            ["list", "--target-host", ""],
            ["build", "--store-path", "./system"],
            ["switch", "--store-path"],
            ["switch", "--rollback", "--flake", ".#test"],
            ["switch", "--flake", ".#test", "--rollback"],
            ["switch", "--store-path", "./system", "--rollback"],
            ["build", "--file"],
            ["build", "--file", "missing.nix"],
            ["build", "--file", "./configuration.nix", "--flake", ".#test"],
            ["list", "--rollback"],
            ["list-generations", "switch"],
            ["switch", "--flake", ".#invalid.name"],
            ["switch", "--flake", ".#test", "extra"],
        ]
        for args in invalid:
            with self.subTest(args=args):
                self.assertNotEqual(run(*args).returncode, 0)
                self.assertFalse((root / "profile-args").exists())
                self.assertFalse((root / "unexpected-build").exists())
        self.assertEqual(run("--help").returncode, 0)


if __name__ == "__main__":
    unittest.main()
