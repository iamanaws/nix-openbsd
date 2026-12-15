"""Boot A, boot B, roll back to A, and recover A through the boot console."""
import argparse
import json
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import FETCH, Guest, clone_state, closure, serve_payload


CHECKS = ('live', 'dns', 'logging', 'doas', 'mail', 'maintenance')


def prepare(args, payload):
    settings = dict(base=args.base_system, a=args.system_a, b=args.system_b,
                    suite=args.suite, fixtures=args.fixtures or '', personal=args.personal_system or '',
                    live_only=int(args.live_only))
    systems = [args.system_a, args.system_b]
    scripts = []
    if args.fixtures:
        systems.append(args.fixtures)
        if args.suite == 'live':
            metadata = json.loads((args.system_a / 'openbsd-system.json').read_text())
            settings['with_cronctl'] = int('cronctl check' in metadata['services']['cron']['check'])
            scripts = ['live-check.sh', 'cron-check.sh', 'ntpd-check.sh', 'ssh-check.sh', 'routing-check.sh']
        else:
            scripts = ['service_checks.py', args.suite + '-check.py']
        if args.suite == 'doas':
            # GC can remove the fixture bundle before the rollback/recovery probes.
            settings['doas_tools'] = (args.fixtures / 'coreutils').resolve(strict=True) / 'bin'
    if args.personal_system:
        systems.append(args.personal_system)
        source = 'path:' + str(args.source.resolve(strict=True))
        roots = json.loads(subprocess.check_output([
            'nix', 'eval', '--impure', '--json', '--file', args.source / 'tests/targets.nix',
            '--argstr', 'flakeRef', source, 'offlineRoots',
        ], text=True))
        systems.extend(roots)
        settings['project'] = roots[0]
        (payload / 'roots').write_text(''.join(root + '\n' for root in roots))
    for script in scripts:
        shutil.copyfile(Path(__file__).with_name(script), payload / script)
    with (payload / 'phase.sh').open('w') as stream:
        for key, value in settings.items():
            print(f'{key}={shlex.quote(str(value))}', file=stream)
        print(f'required=({shlex.join(map(str, systems))})', file=stream)
        stream.write(Path(__file__).with_name('phase.sh').read_text())
    if not args.recovery_state:
        # Resolve the closure only if the guest requests an import.
        return lambda: sorted(closure(*systems) - closure(args.base_system))


def recover(guest, system):
    # The EFI console can drop input. Wait for each character's echo.
    for line in (f'set init {system}/bin/activate-init-native', f'boot {system}/kernel'):
        guest.expect(rb'boot>')
        for byte in line.encode():
            guest.process.stdin.write(bytes([byte]))
            guest.process.stdin.flush()
            guest.expect(re.escape(bytes([byte])), timeout=5)
        guest.send('')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--launcher', required=True, type=Path)
    parser.add_argument('--base-system', required=True, type=Path)
    parser.add_argument('--system-a', required=True, type=Path)
    parser.add_argument('--system-b', required=True, type=Path)
    fixtures = parser.add_mutually_exclusive_group()
    for name in CHECKS:
        fixtures.add_argument(f'--{name}-fixtures', type=Path, help=f'{name} generation test inputs')
    parser.add_argument('--live-only', action='store_true', help='test only installation and live updates')
    parser.add_argument('--timeout', type=int, default=600, help='seconds allowed for each guest operation')
    parser.add_argument('--personal-system', type=Path, help='also boot the native configuration template')
    parser.add_argument('--source', type=Path, default=Path(__file__).resolve().parents[2],
                        help='project source for the personal configuration test')
    parser.add_argument('--recovery-state', type=Path, help='rerun only console recovery on a preserved test disk')
    parser.add_argument('--keep', action='store_true')
    parser.add_argument('--vm-state', type=Path, help='copy a prepared VM as the initial test state')
    args = parser.parse_args()
    args.suite = next((name for name in CHECKS if getattr(args, name + '_fixtures')), '')
    args.fixtures = getattr(args, args.suite + '_fixtures', None)
    if args.timeout <= 0:
        parser.error('--timeout must be positive')
    if args.vm_state and args.recovery_state:
        parser.error('--vm-state and --recovery-state cannot be combined')
    if args.live_only and (not args.fixtures or args.personal_system or args.recovery_state):
        parser.error('--live-only requires service fixtures and excludes personal/recovery tests')
    for name in ('launcher', 'base_system', 'system_a', 'system_b', 'fixtures', 'personal_system', 'recovery_state'):
        path = getattr(args, name)
        if path:
            setattr(args, name, path.resolve(strict=True))

    phases = ['install', 'a'] if args.live_only else ['install', 'a', 'b', 'rollback', 'recovery']
    if args.recovery_state:
        phases = ['recovery']
    if args.personal_system:
        phases.append('personal')
    work = Path(tempfile.mkdtemp(prefix='nixopenbsd-generations.'))
    print(f'Test files: {work}', flush=True)
    state = args.recovery_state or work / 'state'
    if args.vm_state:
        clone_state(args.vm_state, state)
    payload = work / 'public'
    payload.mkdir()
    paths = prepare(args, payload)

    with serve_payload(payload, paths) as url:
        try:
            for phase in phases:
                with Guest(args.launcher, state, work / f'{phase}.log', args.timeout, defer_login=True) as guest:
                    if phase == 'recovery':
                        recover(guest, args.system_a)
                    guest.login()
                    guest.run(f'{FETCH} {url}/phase.sh -o /tmp/phase.sh && bash /tmp/phase.sh {phase} {url}')
                print(f'PASS {phase}', flush=True)
        finally:
            print(f'Logs: {work}', flush=True)

    if not args.keep:
        if not args.recovery_state:
            shutil.rmtree(state)
        shutil.rmtree(payload)
    print('RECOVERY_PASS' if args.recovery_state else
          'LIVE_GENERATIONS_PASS' if args.live_only else 'GENERATIONS_PASS', flush=True)


if __name__ == '__main__':
    main()
