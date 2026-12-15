"""Test boot transaction failures without touching the host's profiles or boot files."""
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest
from test_rebuild import render_rebuild


class GenerationTestCase(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for directory in ('nix/store', 'nix/var/nix/profiles', 'boot/nixos', 'run', 'bin'):
            (self.root / directory).mkdir(parents=True)
        self.profile = self.root / 'nix/var/nix/profiles/system'
        self.a = self.system('a')
        self.b = self.system('b')
        self.profile.with_name('system-1-link').symlink_to(self.a)
        self.profile.symlink_to('system-1-link')
        (self.root / 'run/current-system').symlink_to(self.a)
        (self.root / 'run/booted-system').symlink_to(self.a)
        self.default = self.root / 'boot/nixos/default.conf'
        self.default.write_text(f'set image {self.a}/kernel\n')
        package = Path(__file__).parents[2] / 'pkgs/openbsd/nixos-rebuild'

        def relocate(name):
            return re.sub(r'(?<![\w/])/(?:nix|boot|run|var)\b',
                          lambda match: str(self.root) + match[0], (package / name).read_text())

        live = self.root / 'live.sh'
        live.write_text(relocate('live.sh'))
        state = self.root / 'runtime-state.sh'
        state.write_text(relocate('runtime-state.sh'))
        self.rebuild = render_rebuild(self.root)
        self.script = self.root / 'activation'
        self.script.write_text(relocate('generation-manager.sh')
                               .replace('@runtimeShell@', shutil.which('bash'))
                               .replace('@live@', shlex.quote(str(live)))
                               .replace('@runtimeState@', shlex.quote(str(state)))
                               .replace('@path@', '"$PATH"'))
        self.script.chmod(0o755)
        self.executable('id', 'echo 0')
        self.executable('sync', ':')
        self.executable('nix-store', '''
case "$1" in
    --query) echo "$3" ;;
    --add-root) ln -s "$4" "$2" ;;
esac
''')
        self.executable('nix-env', '''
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
''')
        self.env = os.environ | {'PATH': str(self.root / 'bin') + ':' + os.environ['PATH']}

    def executable(self, name, body):
        path = self.root / 'bin' / name
        path.write_text('#!' + shutil.which('bash') + '\nset -eu\n' + body + '\n')
        path.chmod(0o755)

    def system(self, name):
        path = self.root / 'nix/store' / name
        (path / 'bin').mkdir(parents=True)
        (path / 'system').write_text('x86_64-openbsd')
        (path / 'openbsd-version').write_text('8.0')
        (path / 'kernel').touch()
        (path / 'bin/activate-init-native').touch(mode=0o755)
        (path / 'bin/switch-to-configuration').symlink_to(self.root / 'activation')
        return path

    def run_rebuild(self, *args, success=True):
        result = subprocess.run(['bash', str(self.rebuild), *map(str, args)],
                                env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode == 0, success, result.stdout + result.stderr)
        return result


class BootTests(GenerationTestCase):
    def test_boot_and_rollback_preserve_running_system(self):
        self.run_rebuild('boot', '--store-path', self.b)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertIn(str(self.b), self.default.read_text())
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.run_rebuild('boot', '--rollback')
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertIn(str(self.a), self.default.read_text())
        self.assertTrue(self.profile.with_name('system-2-link').exists())

    def test_direct_boot_does_not_select_a_profile(self):
        result = subprocess.run([self.b / 'bin/switch-to-configuration', 'boot'], env=self.env,
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertIn(str(self.b), self.default.read_text())

    def test_release_transition_uses_running_tools(self):
        (self.a / 'openbsd-version').write_text('7.9')
        (self.b / 'openbsd-version').write_text('8.0')
        manager = self.b / 'bin/switch-to-configuration'
        manager.unlink()
        self.executable('incompatible-userland', 'exit 95')
        manager.symlink_to(self.root / 'bin/incompatible-userland')
        old_entry = self.default.read_text()
        for action in ('switch', 'test', 'dry-activate'):
            result = self.run_rebuild(action, '--store-path', self.b, success=False)
            self.assertIn('requires', result.stderr)
            self.assertEqual(self.profile.resolve(), self.a)
            self.assertEqual(self.default.read_text(), old_entry)
        self.run_rebuild('boot', '--store-path', self.b)
        self.assertIn(str(self.b), self.default.read_text())
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)

        # After reboot, the previous generation can also require a different ABI.
        manager.unlink()
        manager.symlink_to(self.script)
        (self.a / 'bin/switch-to-configuration').unlink()
        (self.a / 'bin/switch-to-configuration').symlink_to(self.root / 'bin/incompatible-userland')
        for name in ('current-system', 'booted-system'):
            link = self.root / 'run' / name
            link.unlink()
            link.symlink_to(self.b)
        self.run_rebuild('switch', '--rollback', success=False)
        self.assertEqual(self.profile.resolve(), self.b)
        self.run_rebuild('boot', '--rollback')
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertIn(str(self.a), self.default.read_text())

    def test_generation_entries_keep_their_own_consoles(self):
        for system, console in [(self.a, 'com0'), (self.b, 'pc0')]:
            (system / 'openbsd-system.json').write_text(json.dumps({
                'version': 1, 'boot': {'console': console},
            }))
        self.run_rebuild('boot', '--store-path', self.b)
        self.assertIn('set tty pc0\n', self.default.read_text())
        self.assertIn('set tty com0\n', self.default.with_name('1.conf').read_text())
        self.assertIn('set tty pc0\n', self.default.with_name('2.conf').read_text())
        self.run_rebuild('boot', '--rollback')
        self.assertIn('set tty com0\n', self.default.read_text())
        self.assertIn('set tty pc0\n', self.default.with_name('2.conf').read_text())

    def test_pc_console_survives_update_and_rollback(self):
        for system in [self.a, self.b]:
            (system / 'openbsd-system.json').write_text(json.dumps({
                'version': 1, 'boot': {'console': 'pc0'},
            }))
        self.run_rebuild('boot', '--store-path', self.b)
        self.run_rebuild('boot', '--rollback')
        for name in ['default.conf', '1.conf', '2.conf']:
            self.assertIn('set tty pc0\n', self.default.with_name(name).read_text())

    def test_legacy_generation_defaults_to_serial(self):
        (self.a / 'openbsd-system.json').write_text(json.dumps({'version': 1, 'boot': {}}))
        self.run_rebuild('boot', '--store-path', self.b)
        self.run_rebuild('boot', '--rollback')
        self.assertIn('set tty com0\n', self.default.read_text())

    def test_invalid_console_preserves_boot_default_and_allows_rollback(self):
        old = self.default.read_text()
        for console in ['invalid', 'pc0\nboot /bad/kernel']:
            with self.subTest(console=console):
                (self.b / 'openbsd-system.json').write_text(json.dumps({
                    'version': 1, 'boot': {'console': console},
                }))
                result = self.run_rebuild('boot', '--store-path', self.b, success=False)
                self.assertIn('invalid boot console', result.stderr)
                self.assertEqual(self.profile.resolve(), self.b)
                self.assertEqual(self.default.read_text(), old)
        self.default.with_name('2.conf').write_text('stale entry\n')
        self.run_rebuild('boot', '--rollback')
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertFalse(self.default.with_name('2.conf').exists())

    def test_failed_boot_file_commit_keeps_selected_profile(self):
        old = self.default.read_text()
        self.executable('mv', 'exit 1')
        self.run_rebuild('boot', '--store-path', self.b, success=False)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertEqual(self.default.read_text(), old)
        self.assertFalse((self.root / 'run/openbsd-system.lock').exists())

    def test_invalid_system_does_not_change_selection(self):
        (self.b / 'system').write_text('x86_64-linux')
        self.run_rebuild('boot', '--store-path', self.b, success=False)
        self.assertEqual(self.profile.resolve(), self.a)

    def test_lock_prevents_concurrent_activation(self):
        old = self.default.read_text()
        (self.root / 'run/openbsd-system.lock').mkdir()
        self.run_rebuild('boot', '--store-path', self.b, success=False)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertEqual(self.default.read_text(), old)


if __name__ == '__main__':
    unittest.main()
