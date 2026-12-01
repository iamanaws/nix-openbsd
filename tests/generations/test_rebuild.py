"""Check that rebuilding never activates after a failed build."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest


def render_rebuild(root):
    source = Path(__file__).parents[2] / 'pkgs/openbsd/nixos-rebuild/nixos-rebuild.sh'
    script = root / 'nixos-rebuild'
    text = re.sub(r'(?<![\w/])/(?:nix|boot|run)\b', lambda m: str(root) + m[0], source.read_text())
    script.write_text(text
                      .replace('@runtimeShell@', shutil.which('bash'))
                      .replace('@path@', str(root / 'bin'))
                      .replace('@systemExpression@', '/project/default.nix'))
    return script


class RebuildTests(unittest.TestCase):
    def test_build_and_activation(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script = render_rebuild(root)
            (root / 'bin').mkdir()
            target = root / 'nix/store/system'
            (target / 'bin').mkdir(parents=True)
            (target / 'system').write_text('x86_64-openbsd')
            (target / 'kernel').touch()
            (target / 'bin/activate-init-native').touch(mode=0o755)
            (root / 'boot/nixos').mkdir(parents=True)
            profile = root / 'nix/var/nix/profiles/system'
            profile.parent.mkdir(parents=True)
            profile.symlink_to(target)

            def executable(path, text):
                path.write_text('#!' + shutil.which('bash') + '\nset -eu\n' + text)
                path.chmod(0o755)

            executable(root / 'bin/id', 'echo "${TEST_UID:-0}"\n')
            executable(root / 'bin/nix', '''
printf '%s\n' "$@" > build-args
test "${FAIL_BUILD:-0}" = 0
while [[ "$1" != --out-link ]]; do shift; done
ln -sfn "$PWD/nix/store/system" "$2"
echo "$PWD/nix/store/system"
''')
            (root / 'bin/nix-build').symlink_to('nix')
            executable(root / 'bin/nix-env', 'printf "%s\\n" "$@" > profile-args\n')
            executable(target / 'bin/switch-to-configuration',
                       'printf "%s\\n" "$@" > activated\n')
            env = os.environ | {'PATH': str(root / 'bin') + ':' + os.environ['PATH']}

            def run(action, *args, **extra):
                return subprocess.run(['bash', str(script.resolve()), action,
                                       *(args or ['--flake', './a directory#my-openbsd'])], cwd=root,
                                      env=env | extra, capture_output=True, text=True)

            self.assertEqual(run('build', TEST_UID='1000').returncode, 0)
            self.assertFalse((root / 'activated').exists())
            self.assertEqual((root / 'build-args').read_text().splitlines(), [
                'build', '--out-link', 'result', '--print-out-paths',
                './a directory#nixosConfigurations.my-openbsd.config.system.build.toplevel'])
            self.assertNotEqual(run('switch', FAIL_BUILD='1').returncode, 0)
            self.assertFalse((root / 'activated').exists())
            self.assertNotEqual(run('switch', TEST_UID='1000').returncode, 0)
            self.assertFalse((root / 'activated').exists())
            self.assertFalse((root / 'profile-args').exists())
            (root / 'result').unlink()
            self.assertEqual(run('test').returncode, 0)
            link = Path((root / 'build-args').read_text().splitlines()[2])
            self.assertFalse((root / 'result').exists())
            self.assertFalse(link.exists())
            self.assertEqual((root / 'activated').read_text(), 'test\n')
            (root / 'activated').unlink()
            config = root / 'my configuration.nix'
            config.touch()
            file_args = ['--file', config.name]
            result = run('build', *file_args, TEST_UID='1000')
            self.assertEqual(result.returncode, 0)
            self.assertEqual(result.stdout.splitlines(), [str(target)])
            self.assertEqual((root / 'build-args').read_text().splitlines(), [
                '/project/default.nix', '--out-link', 'result', '--argstr', 'configuration', str(config)])
            image_args = ['--image-variant', 'raw-installer']
            self.assertEqual(run('build-image', *image_args, *file_args, TEST_UID='1000').returncode, 0)
            self.assertEqual((root / 'build-args').read_text().splitlines(), [
                '/project/default.nix', '--out-link', 'result', '--argstr', 'imageVariant',
                'raw-installer', '--argstr', 'configuration', str(config)])
            self.assertEqual(run('build-image', *image_args, '--flake', '.#test', TEST_UID='1000').returncode, 0)
            self.assertEqual((root / 'build-args').read_text().splitlines(), [
                'build', '--out-link', 'result', '--print-out-paths',
                '.#nixosConfigurations.test.config.system.build.images.raw-installer'])
            self.assertFalse((root / 'activated').exists())
            self.assertNotEqual(run('boot', *file_args, FAIL_BUILD='1').returncode, 0)
            self.assertFalse((root / 'activated').exists())
            self.assertEqual(run('boot', *file_args).returncode, 0)
            self.assertEqual((root / 'activated').read_text(), 'boot\n')
            self.assertEqual((root / 'profile-args').read_text().splitlines(),
                             ['--profile', str(profile), '--set', str(target)])

    def test_generation_commands(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            script = render_rebuild(root)
            (root / 'bin').mkdir()

            def executable(name, text):
                path = root / 'bin' / name
                path.write_text('#!' + shutil.which('bash') + '\nset -eu\n' + text)
                path.chmod(0o755)

            executable('id', 'echo "${TEST_UID:-0}"\n')
            executable('nix', 'touch unexpected-build; exit 1\n')
            executable('nix-env', 'printf "%s\\n" "$@" > profile-args; exit "${PROFILE_STATUS:-0}"\n')
            env = os.environ | {'PATH': str(root / 'bin') + ':' + os.environ['PATH']}

            def run(*args, **extra):
                (root / 'profile-args').unlink(missing_ok=True)
                return subprocess.run(['bash', str(script.resolve()), *args], cwd=root,
                                      env=env | extra, capture_output=True, text=True)

            (root / 'boot/nixos').mkdir(parents=True)
            profile = root / 'nix/var/nix/profiles/system'
            for command in ('list-generations', 'list'):
                self.assertEqual(run(command, TEST_UID='1000').returncode, 0)
                self.assertEqual((root / 'profile-args').read_text().splitlines(),
                                 ['--profile', str(profile), '--list-generations'])

            for args in (['switch', '--rollback'], ['boot', '--store-path', './system']):
                self.assertNotEqual(run(*args, TEST_UID='1000').returncode, 0)
                self.assertFalse((root / 'profile-args').exists())
            self.assertEqual(run('--rollback', 'boot', PROFILE_STATUS='7').returncode, 7)
            self.assertEqual((root / 'profile-args').read_text().splitlines(),
                             ['--profile', str(profile), '--rollback'])

            invalid = [[], ['rollback'], ['build', '--rollback'], ['test', '--rollback'],
                       ['build', '--store-path', './system'], ['switch', '--store-path'],
                       ['switch', '--rollback', '--flake', '.#test'],
                       ['switch', '--flake', '.#test', '--rollback'],
                       ['switch', '--store-path', './system', '--rollback'],
                       ['build', '--file'], ['build', '--file', 'missing.nix'],
                       ['build', '--file', './configuration.nix', '--flake', '.#test'],
                       ['list', '--rollback'], ['list-generations', 'switch'],
                       ['switch', '--flake', '.#invalid.name'],
                       ['switch', '--flake', '.#test', 'extra']]
            for args in invalid:
                with self.subTest(args=args):
                    self.assertNotEqual(run(*args).returncode, 0)
                    self.assertFalse((root / 'profile-args').exists())
                    self.assertFalse((root / 'unexpected-build').exists())
            self.assertEqual(run('--help').returncode, 0)


if __name__ == '__main__':
    unittest.main()
