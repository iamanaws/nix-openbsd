"""Test a published system rebuild in a fresh VM from an earlier release."""
import argparse
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import Guest


def check_plan(plan):
    builds = re.findall(r'^  (/nix/store/\S+\.drv)$', plan, re.MULTILINE)
    if not builds:
        return
    graph = json.loads(subprocess.check_output(['nix', 'derivation', 'show', *builds]))
    for name, drv in graph['derivations'].items():
        attrs = drv.get('structuredAttrs') or drv['env']
        # Nixpkgs builds generated files and substituted scripts locally by design.
        if attrs.get('preferLocalBuild') in (True, '1'):
            if attrs.get('allowSubstitutes') in (False, ''):
                continue
            if attrs.get('buildCommand') and not (attrs.get('src') or attrs.get('srcs')):
                continue
        raise RuntimeError(f'Update requires an uncached package: {name}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline', help='flake providing the previous native VM')
    parser.add_argument('target', help='published flake revision to check inside the guest')
    args = parser.parse_args()
    if os.uname().machine != 'x86_64' or not os.access('/dev/kvm', os.R_OK | os.W_OK):
        parser.error('this test requires amd64 KVM')

    installable = args.target + '#native-system'
    # Keep the target derivations available to inspect the guest's build plan.
    subprocess.run(['nix', 'eval', '--accept-flake-config', '--raw', installable + '.drvPath'],
                   stdout=subprocess.DEVNULL, check=True)
    target = shlex.quote(installable)
    os.environ['NIX_VM_ACCEL'] = 'kvm'
    with tempfile.TemporaryDirectory(prefix='nix-openbsd-cache-vm.') as directory:
        work = Path(directory)
        launcher = work / 'launcher'
        subprocess.run(['nix', 'build', '--accept-flake-config', args.baseline + '#native-vm',
                        '-o', launcher], check=True)
        log = work / 'console.log'
        try:
            with Guest(launcher, work / 'state', log, timeout=900) as guest:
                guest.run(f'target=$(nix eval --log-format raw --accept-flake-config --raw {target}.outPath)')
                guest.run('! nix-store --check-validity "$target"')
                offset = log.stat().st_size
                guest.run(f'nix build --log-format raw --accept-flake-config --dry-run {target}')
                with log.open('rb') as console:
                    console.seek(offset)
                    plan = console.read().decode(errors='replace').replace('\r', '')
                check_plan(plan)
                guest.run(f'nix build --log-format raw --accept-flake-config --no-link {target}')
                guest.run('nix-store --verify-path "$target"')
        except Exception:
            if log.exists():
                print(log.read_text(errors='replace')[-5000:], file=sys.stderr)
            raise
    print('PASS: rebuilt native-system from the previous image')


if __name__ == '__main__':
    main()
