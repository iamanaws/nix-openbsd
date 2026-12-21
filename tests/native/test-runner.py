"""Exercise recipe transfer and output import with a simulated console guest."""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="openbsd-runner-test-")
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)
        self.bin = self.work / "bin"
        self.bin.mkdir()
        self.state = self.work / "state"
        self.state.mkdir()
        self.write_executable(
            "nix-store",
            """
import os, pathlib, sys
args = sys.argv[1:]
if '--query' in args:
    print('/nix/store/00000000000000000000000000000000-base')
    print('/nix/store/33333333333333333333333333333333-shared')
    if args[-1].endswith('recipes'):
        print('/nix/store/11111111111111111111111111111111-recipes')
elif '--export' in args:
    expected = ['/nix/store/11111111111111111111111111111111-recipes',
                '/nix/store/33333333333333333333333333333333-shared']
    assert sys.stdin.read().splitlines() == ([] if os.environ.get('CACHED') else expected)
    sys.stdout.buffer.write(b'recipes')
elif '--check-validity' in args:
    closure = sys.stdin.read().splitlines()
    assert len(closure) == 2
    if not os.environ.get('CACHED'):
        print(closure[-1])
elif '--import' in args:
    assert sys.stdin.buffer.read() == b'outputs'
    if not os.environ.get('CACHED'):
        print('/nix/store/22222222222222222222222222222222-native')
elif '--add-root' in args:
    link = pathlib.Path(args[args.index('--add-root')+1])
    for i, root in enumerate(sys.stdin.read().splitlines()):
        (link if not i else link.with_suffix(f'.{i}')).symlink_to(root)
else:
    raise AssertionError(args)
""",
        )
        self.launcher = self.write_executable(
            "guest",
            """
import os, re, sys, urllib.request
print('login:', flush=True)
assert input() == 'root'
print('Password:', flush=True)
assert input() == 'toor'
print('root@guest:~#', flush=True)
assert 'stty -echo' in input()
print('\\nTEST_GUEST_READY', flush=True)

def done(command):
    print('\\n' + re.search('TEST_COMMAND_[a-z0-9]+', command).group() + ':0', flush=True)

command = input()
url = re.search(r'http://[^ ]+', command).group().replace('10.0.2.2', '127.0.0.1')
assert '--retry' in command and '--check-validity --print-invalid --stdin' in command
base, recipes, shared = urllib.request.urlopen(url).read().splitlines(keepends=True)
assert base.endswith(b'-base\\n') and shared.endswith(b'-shared\\n')
archive = url.removesuffix('/paths') + '/source.nar'
try:
    urllib.request.urlopen(archive, data=b'/nix/store/44444444444444444444444444444444-unrelated\\n')
except urllib.error.HTTPError as error:
    assert error.code == 400
else:
    raise AssertionError('Accepted an input outside the recipe closure')
missing = b'' if os.environ.get('CACHED') else recipes + shared
assert urllib.request.urlopen(archive, data=missing).read() == b'recipes'
done(command)
command = input()
if '--all;' in command:
    export = re.search(r'NATIVE_EXPORT_URL=([^ ]+)', command).group(1).replace('10.0.2.2', '127.0.0.1')
    root = b'/nix/store/22222222222222222222222222222222-native\\n'
    closure = b'/nix/store/00000000000000000000000000000000-base\\n' + root
    missing = urllib.request.urlopen(export + '/missing', data=root + b'\\n' + closure).read()
    assert missing == (b'' if os.environ.get('CACHED') else root)
    if not os.environ.get('SKIP_EXPORT'):
        request = urllib.request.Request(export + '/outputs.nar', data=b'outputs', method='PUT')
        assert urllib.request.urlopen(request).status == 200
done(command)
assert input() == 'shutdown -p now'
""",
        )

    def write_executable(self, name, text):
        path = self.bin / name
        path.write_text(f"#!{sys.executable}\n" + text.lstrip())
        path.chmod(0o755)
        return path

    def run_runner(self, *flags, skip_export=False, cached=False):
        env = os.environ | {
            "PATH": str(self.bin) + os.pathsep + os.environ["PATH"],
            "OPENBSD_VM_TIMEOUT": "10",
        }
        if skip_export:
            env["SKIP_EXPORT"] = "1"
        if cached:
            env["CACHED"] = "1"
        return subprocess.run(
            [
                sys.executable,
                str(Path(__file__).with_name("run.py")),
                str(self.launcher),
                "/nix/store/11111111111111111111111111111111-recipes",
                "--state-dir",
                str(self.state),
                *flags,
            ],
            env=env,
            text=True,
            capture_output=True,
            timeout=20,
            check=False,
        )

    def test_all_imports_and_roots_outputs(self):
        result = self.run_runner("--all")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        root = self.state / "outputs/.gc-root"
        self.assertEqual(os.readlink(root), "/nix/store/22222222222222222222222222222222-native")
        self.assertFalse(list(self.state.glob("*.nar")))

    def test_cached_outputs_are_still_rooted(self):
        result = self.run_runner("--all", cached=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.state / "imported-paths").read_text(), "")
        self.assertTrue((self.state / "outputs/.gc-root").is_symlink())

    def test_existing_mode_needs_no_export(self):
        result = self.run_runner("--nix")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.state / "outputs").exists())

    def test_stale_export_cannot_pass_a_new_run(self):
        (self.state / "outputs.nar").write_bytes(b"outputs")
        result = self.run_runner("--all", skip_export=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Guest did not export native outputs", result.stderr)
        self.assertTrue(self.state.exists())


if __name__ == "__main__":
    unittest.main()
