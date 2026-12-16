"""Test boot transaction failures without touching the host's profiles or boot files."""

import subprocess
import unittest

from rebuild import GenerationTestCase, write_metadata


class BootTests(GenerationTestCase):
    def test_boot_and_rollback_preserve_running_system(self):
        self.run_rebuild("boot", "--store-path", self.b)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertIn(str(self.b), self.default.read_text())
        self.assertEqual(self.current.resolve(), self.a)
        self.run_rebuild("boot", "--rollback")
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertIn(str(self.a), self.default.read_text())
        self.assertTrue(self.profile.with_name("system-2-link").exists())

    def test_direct_boot_does_not_select_a_profile(self):
        result = subprocess.run(
            [self.b / "bin/switch-to-configuration", "boot"],
            cwd=self.root,
            env=self.env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertIn(str(self.b), self.default.read_text())

    def test_release_transition_uses_running_tools(self):
        (self.a / "openbsd-version").write_text("7.9")
        (self.b / "openbsd-version").write_text("8.0")
        manager = self.b / "bin/switch-to-configuration"
        manager.unlink()
        self.executable("incompatible-userland", "exit 95")
        manager.symlink_to(self.root / "bin/incompatible-userland")
        old_entry = self.default.read_text()
        for action in ("switch", "test", "dry-activate"):
            result = self.run_rebuild(action, "--store-path", self.b, success=False)
            self.assertIn("requires", result.stderr)
            self.assertEqual(self.profile.resolve(), self.a)
            self.assertEqual(self.default.read_text(), old_entry)
        self.run_rebuild("boot", "--store-path", self.b)
        self.assertIn(str(self.b), self.default.read_text())
        self.assertEqual(self.current.resolve(), self.a)

        # After reboot, the previous generation can also require a different ABI.
        manager.unlink()
        manager.symlink_to(self.script)
        (self.a / "bin/switch-to-configuration").unlink()
        (self.a / "bin/switch-to-configuration").symlink_to(self.root / "bin/incompatible-userland")
        for name in ("current-system", "booted-system"):
            link = self.root / "run" / name
            link.unlink()
            link.symlink_to(self.b)
        self.run_rebuild("switch", "--rollback", success=False)
        self.assertEqual(self.profile.resolve(), self.b)
        self.run_rebuild("boot", "--rollback")
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertIn(str(self.a), self.default.read_text())

    def test_generation_entries_keep_their_own_consoles(self):
        for system, console in [(self.a, "com0"), (self.b, "pc0")]:
            write_metadata(system, boot={"console": console})
        self.run_rebuild("boot", "--store-path", self.b)
        self.assertIn("set tty pc0\n", self.default.read_text())
        self.assertIn("set tty com0\n", self.default.with_name("1.conf").read_text())
        self.assertIn("set tty pc0\n", self.default.with_name("2.conf").read_text())
        self.run_rebuild("boot", "--rollback")
        self.assertIn("set tty com0\n", self.default.read_text())
        self.assertIn("set tty pc0\n", self.default.with_name("2.conf").read_text())

    def test_pc_console_survives_update_and_rollback(self):
        for system in [self.a, self.b]:
            write_metadata(system, boot={"console": "pc0"})
        self.run_rebuild("boot", "--store-path", self.b)
        self.run_rebuild("boot", "--rollback")
        for name in ["default.conf", "1.conf", "2.conf"]:
            self.assertIn("set tty pc0\n", self.default.with_name(name).read_text())

    def test_legacy_generation_defaults_to_serial(self):
        write_metadata(self.a, boot={})
        self.run_rebuild("boot", "--store-path", self.b)
        self.run_rebuild("boot", "--rollback")
        self.assertIn("set tty com0\n", self.default.read_text())

    def test_invalid_console_preserves_boot_default_and_allows_rollback(self):
        old = self.default.read_text()
        for console in ["invalid", "pc0\nboot /bad/kernel"]:
            with self.subTest(console=console):
                write_metadata(self.b, boot={"console": console})
                result = self.run_rebuild("boot", "--store-path", self.b, success=False)
                self.assertIn("invalid boot console", result.stderr)
                self.assertEqual(self.profile.resolve(), self.b)
                self.assertEqual(self.default.read_text(), old)
        self.default.with_name("2.conf").write_text("stale entry\n")
        self.run_rebuild("boot", "--rollback")
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertFalse(self.default.with_name("2.conf").exists())

    def test_failed_boot_file_commit_keeps_selected_profile(self):
        old = self.default.read_text()
        self.executable("mv", "exit 1")
        self.run_rebuild("boot", "--store-path", self.b, success=False)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertEqual(self.default.read_text(), old)
        self.assertFalse((self.root / "run/openbsd-system.lock").exists())

    def test_invalid_system_does_not_change_selection(self):
        (self.b / "system").write_text("x86_64-linux")
        self.run_rebuild("boot", "--store-path", self.b, success=False)
        self.assertEqual(self.profile.resolve(), self.a)

    def test_lock_prevents_concurrent_activation(self):
        old = self.default.read_text()
        (self.root / "run/openbsd-system.lock").mkdir()
        self.run_rebuild("boot", "--store-path", self.b, success=False)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertEqual(self.default.read_text(), old)


if __name__ == "__main__":
    unittest.main()
