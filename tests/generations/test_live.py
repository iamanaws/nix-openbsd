"""Exercise live-switch recovery with controlled service and activation failures."""
import json
import shutil
import unittest
from test_boot import GenerationTestCase


class LiveTests(GenerationTestCase):
    def setUp(self):
        super().setUp()
        self.running = self.root / 'running'
        self.running.touch()
        self.events = self.root / 'events'
        self.events.touch()
        (self.b / 'kernel').unlink()
        (self.b / 'kernel').symlink_to(self.a / 'kernel')
        (self.a / 'init').touch()
        (self.b / 'init').symlink_to(self.a / 'init')
        for system in (self.a, self.b):
            (system / 'etc/rc.d').mkdir(parents=True)
            (system / 'etc/rc.order').mkdir()
            # NixBSD generates phase files without a final newline.
            (system / 'etc/rc.order/40').write_text('start_daemon app')
            script = system / 'etc/rc.d/app'
            script.write_text(f'''#!{shutil.which('bash')}
echo '{system.name}' "$1" >> {self.events}
case "$1" in
    check) test -f {self.running} ;;
    start) test ! -f {system}/fail-start && touch {self.running} ;;
    reload) test ! -f {system}/fail-reload ;;
    stop) rm {self.running} 2>/dev/null || true ;;
esac
''')
            script.chmod(0o755)
            activate = system / 'activate'
            activate.write_text(f'''#!{shutil.which('bash')}
set -e
echo 'activate {system.name}' >> {self.events}
test "$(readlink -f {self.root}/nix/var/nix/gcroots/openbsd-system.*/current)" = {self.a}
test "$(readlink -f {self.root}/nix/var/nix/gcroots/openbsd-system.*/target)" = {self.b}
ln -sfn {system} {self.root}/run/current-system
test ! -f {system}/fail-activate
''')
            activate.chmod(0o755)
            (system / 'openbsd-system.json').write_text(json.dumps({
                'version': 1, 'boot': {},
                'etc': {'app.conf': str(system / 'config'), 'terminfo': str(system / 'terminfo')},
                'services': {'app': {'script': str(script),
                                    'files': ['app.conf'], 'check': ''}},
            }))

    def test_boot_and_rollback_leave_live_services_untouched(self):
        for target, args in [(self.b, ('--store-path', self.b)), (self.a, ('--rollback',))]:
            with self.subTest(target=target.name):
                self.run_rebuild('boot', *args)
                self.assertEqual(self.profile.resolve(), target)
                self.assertIn(str(target / 'kernel'), self.default.read_text())
                self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
                self.assertTrue(self.running.exists())
                self.assertEqual(self.events.read_text(), '')

    def test_switch_selects_profile_before_activation(self):
        activate = self.b / 'activate'
        activate.write_text(activate.read_text().replace(
            'set -e', f'set -e\ntest "$(readlink -f {self.profile})" = {self.b}'))
        self.run_rebuild('switch', '--store-path', self.b)
        self.assertEqual(self.profile.resolve(), self.b)

    def test_temporary_activation_keeps_boot_selection(self):
        self.run_rebuild('test', '--store-path', self.b)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.b)
        self.assertEqual(self.profile.resolve(), self.a)
        self.assertTrue(self.running.exists())

    def test_failed_start_restores_old_system_and_service(self):
        (self.b / 'fail-start').touch()
        self.run_rebuild('switch', '--store-path', self.b, success=False)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertTrue(self.running.exists())
        self.assertIn('activate a', self.events.read_text())

    def test_activation_failure_recovers(self):
        (self.b / 'fail-activate').touch()
        self.run_rebuild('switch', '--store-path', self.b, success=False)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertTrue(self.running.exists())

    def test_failed_boot_commit_restores_live_configuration(self):
        default = self.default.read_text()
        self.executable('mv', 'exit 1')
        self.run_rebuild('switch', '--store-path', self.b, success=False)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertEqual(self.default.read_text(), default)
        self.assertTrue(self.running.exists())

    def test_dry_activation_does_not_stop_or_activate(self):
        self.run_rebuild('dry-activate', '--store-path', self.b)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertNotIn('stop', self.events.read_text())
        self.assertNotIn('activate', self.events.read_text())

    def test_invalid_configuration_does_not_stop_or_activate(self):
        meta = self.b / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['services']['app']['check'] = 'false'
        meta.write_text(json.dumps(content))
        self.run_rebuild('switch', '--store-path', self.b, success=False)
        self.assertEqual(self.events.read_text(), '')
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertEqual(self.profile.resolve(), self.b)

    def enable_oneshot(self):
        for system in (self.a, self.b):
            meta = system / 'openbsd-system.json'
            content = json.loads(meta.read_text())
            content['services']['app']['oneshot'] = True
            meta.write_text(json.dumps(content))

    def test_oneshot_success_does_not_require_a_running_process(self):
        self.enable_oneshot()
        self.running.unlink()
        # A completed oneshot has no process for rc.d check to find.
        script = self.b / 'etc/rc.d/app'
        script.write_text(script.read_text().replace(f'touch {self.running}', ':'))
        self.run_rebuild('switch', '--store-path', self.b)
        self.assertFalse(self.running.exists())
        self.assertIn('b start', self.events.read_text())
        self.assertNotIn('b check', self.events.read_text())
        self.assertNotIn('stop', self.events.read_text())

    def test_oneshot_replaced_by_daemon_starts_daemon(self):
        meta = self.a / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['services']['app']['oneshot'] = True
        meta.write_text(json.dumps(content))
        self.running.unlink()
        self.run_rebuild('switch', '--store-path', self.b)
        self.assertTrue(self.running.exists())
        self.assertIn('b check', self.events.read_text())

    def test_failed_oneshot_recovers_the_previous_configuration(self):
        self.enable_oneshot()
        self.running.unlink()
        (self.b / 'fail-start').touch()
        self.run_rebuild('switch', '--store-path', self.b, success=False)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertEqual(self.profile.resolve(), self.b)

    def test_service_without_handler_restarts(self):
        for system in (self.a, self.b):
            meta = system / 'openbsd-system.json'
            content = json.loads(meta.read_text())
            content['services']['app'] = {'script': str(system / 'script'), 'live': False}
            meta.write_text(json.dumps(content))
        self.run_rebuild('switch', '--store-path', self.b)
        self.assertIn('a stop', self.events.read_text())
        self.assertIn('b start', self.events.read_text())

    def test_candidate_can_reload_a_legacy_service(self):
        self.enable_reload()
        meta = self.a / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['services']['app'].update(live=False, files=[], reload=False)
        meta.write_text(json.dumps(content))
        self.run_rebuild('switch', '--store-path', self.b)
        self.assertIn('b reload', self.events.read_text())
        self.assertNotIn('stop', self.events.read_text())

    def test_metadata_and_unrelated_files_leave_daemon_running(self):
        meta = self.b / 'openbsd-system.json'
        content = json.loads((self.a / 'openbsd-system.json').read_text())
        content['etc']['arbitrary/path'] = 'new-file'
        content['services']['app'].update(check='false', reload=True, before=['LOGIN'])
        meta.write_text(json.dumps(content))
        self.run_rebuild('switch', '--store-path', self.b)
        self.assertEqual(self.events.read_text().splitlines(), ['activate b'])

    def test_disabled_service_stops_and_stays_stopped(self):
        meta = self.b / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['services']['app']['flags'] = 'NO'
        meta.write_text(json.dumps(content))
        self.run_rebuild('switch', '--store-path', self.b)
        self.assertIn('a stop', self.events.read_text())
        self.assertFalse(self.running.exists())

    def test_rejected_sysctl_with_zero_exit_status_recovers(self):
        (self.b / 'etc/sysctl.conf').write_text('net.test=9\n')
        self.executable('sysctl', """if [ "$1" = -n ]; then echo 0; else echo 'sysctl: invalid value' >&2; fi""")
        result = self.run_rebuild('test', '--store-path', self.b, success=False)
        self.assertIn('invalid value', result.stderr)
        self.assertTrue(self.running.exists())
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)

    def test_manual_mount_entry_can_change_live(self):
        meta = self.b / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['boot']['fileSystems'] = {'/archive': {'options': ['noauto'], 'device': '/dev/sd2a'}}
        meta.write_text(json.dumps(content))
        self.run_rebuild('test', '--store-path', self.b)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.b)

    def test_switch_applies_services_and_defers_boot_changes(self):
        (self.b / 'kernel').unlink()
        (self.b / 'kernel').touch()
        (self.b / 'init').unlink()
        (self.b / 'init').touch()
        meta = self.b / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['boot'] = {'console': 'pc0', 'fileSystems': {'/': {'options': [], 'writable': False}}}
        meta.write_text(json.dumps(content))
        result = self.run_rebuild('switch', '--store-path', self.b)
        self.assertEqual(result.stdout.splitlines(), [str(self.b)])
        self.assertIn('activating the configuration...', result.stderr)
        self.assertIn('Done. The new configuration is ', result.stderr)
        for name in ['kernel', 'init', 'boot console', 'filesystems']:
            self.assertIn(name, result.stderr)
        self.assertIn('b start', self.events.read_text())
        self.assertEqual((self.root / 'run/current-system').resolve(), self.b)
        self.assertEqual((self.root / 'run/booted-system').resolve(), self.a)
        self.assertIn(str(self.b / 'kernel'), self.default.read_text())
        self.assertIn('set tty pc0', self.default.read_text())
        self.assertIn('kernel', self.run_rebuild('dry-activate', '--store-path', self.b).stderr)
        self.assertNotIn('boot console', self.run_rebuild('dry-activate', '--store-path', self.a).stderr)

    def test_blocked_switch_requires_explicit_boot(self):
        (self.b / 'etc/sysctl.conf').write_text('kern.securelevel=2\n')
        preview = self.run_rebuild('dry-activate', '--store-path', self.b)
        self.assertIn('securelevel', preview.stderr)
        self.run_rebuild('test', '--store-path', self.b, success=False)
        self.assertEqual(self.profile.resolve(), self.a)
        original = self.default.read_text()
        result = self.run_rebuild('switch', '--store-path', self.b, success=False)
        self.assertIn("'nixos-rebuild boot'", result.stderr)
        self.assertNotIn('--store-path', result.stderr)
        self.assertEqual(self.default.read_text(), original)
        self.assertFalse(self.default.with_name('2.conf').exists())
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertEqual(self.profile.resolve(), self.b)
        self.run_rebuild('boot', '--store-path', self.b)
        self.assertEqual(set(self.events.read_text().splitlines()), {'a check'})
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertIn(str(self.b / 'kernel'), self.default.read_text())

    def test_ipsec_association_change_blocks_other_service_updates(self):
        self.executable('ipsecctl', 'test "$1" = -nv && cat')
        for system in (self.a, self.b):
            meta = system / 'openbsd-system.json'
            content = json.loads(meta.read_text())
            content['ipsecCommand'] = [str(self.root / 'bin/ipsecctl')]
            content['services']['ipsec'] = {
                'script': 'ipsec', 'files': ['ipsec.conf'], 'oneshot': True,
            }
            content['etc']['ipsec.conf'] = str(system / 'policy')
            meta.write_text(json.dumps(content))
            (system / 'etc/ipsec.conf').write_text('esp transport from 192.0.2.1 to 192.0.2.2\n')
        original = self.default.read_text()
        result = self.run_rebuild('switch', '--store-path', self.b, success=False)
        self.assertIn('IPsec cannot replace these security associations atomically', result.stderr)
        self.assertEqual(self.default.read_text(), original)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)
        self.assertEqual(self.events.read_text().splitlines(), ['a check'])

    def test_live_upgrade_from_legacy_serial_metadata(self):
        meta = self.b / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['boot']['console'] = 'com0'
        meta.write_text(json.dumps(content))
        self.run_rebuild('test', '--store-path', self.b)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.b)
        self.assertEqual(self.profile.resolve(), self.a)

    def enable_reload(self):
        for system in (self.a, self.b):
            meta = system / 'openbsd-system.json'
            content = json.loads(meta.read_text())
            # The daemon script stays the same; only app.conf changes.
            content['services']['app'].update(script='unchanged-rc-script', reload=True)
            meta.write_text(json.dumps(content))

    def test_configuration_reload_keeps_service_running(self):
        self.enable_reload()
        self.run_rebuild('switch', '--store-path', self.b)
        events = self.events.read_text()
        self.assertIn('b reload', events)
        self.assertNotIn('stop', events)
        self.assertNotIn('start', events)
        self.assertTrue(self.running.exists())
        self.assertEqual(self.profile.resolve(), self.b)

    def test_failed_reload_restores_configuration_without_restart(self):
        self.enable_reload()
        (self.b / 'fail-reload').touch()
        self.run_rebuild('switch', '--store-path', self.b, success=False)
        events = self.events.read_text()
        self.assertIn('b reload', events)
        self.assertIn('a reload', events)
        self.assertNotIn('stop', events)
        self.assertNotIn('start', events)
        self.assertTrue(self.running.exists())
        self.assertEqual(self.profile.resolve(), self.b)
        self.assertEqual((self.root / 'run/current-system').resolve(), self.a)

    def test_changed_daemon_still_restarts(self):
        self.enable_reload()
        meta = self.b / 'openbsd-system.json'
        content = json.loads(meta.read_text())
        content['services']['app']['flags'] = '--changed'
        meta.write_text(json.dumps(content))
        self.run_rebuild('switch', '--store-path', self.b)
        events = self.events.read_text()
        self.assertIn('a stop', events)
        self.assertIn('b start', events)
        self.assertNotIn('reload', events)

    def test_configuration_reload_keeps_stopped_service_stopped(self):
        self.enable_reload()
        self.running.unlink()
        self.run_rebuild('switch', '--store-path', self.b)
        events = self.events.read_text()
        self.assertNotIn('reload', events)
        self.assertNotIn('start', events)
        self.assertFalse(self.running.exists())


if __name__ == '__main__':
    unittest.main()
