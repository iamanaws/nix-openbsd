"""Boot two managed releases and roll back in a disposable amd64 VM."""
import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import Guest


def check_release(guest, system, release, phase):
    guest.run(f'test "$(uname -r)" = {shlex.quote(release)}')
    for link in ('/run/current-system', '/run/booted-system'):
        guest.run(f'test "$(readlink -f {link})" = {shlex.quote(str(system))}')
    guest.run('/etc/rc.d/sshd check && /etc/rc.d/nix_daemon check')
    expression = ('derivation { system = "x86_64-openbsd"; '
                  f'name = "release-test-{phase}"; builder = (builtins.storePath {json.dumps(str(system))}) + "/sw/bin/bash"; '
                  'args = [ "-c" "echo ok > $out" ]; }')
    guest.run(f'nix-build --no-out-link --option substitute false -E {shlex.quote(expression)}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--launcher', type=Path, required=True, help='VM launcher for the old system')
    parser.add_argument('--from-system', type=Path, required=True)
    parser.add_argument('--to-system', type=Path, required=True)
    args = parser.parse_args()
    if not os.access('/dev/kvm', os.R_OK | os.W_OK):
        parser.error('requires KVM')
    old, new = (p.resolve(strict=True) for p in (args.from_system, args.to_system))
    releases = [(p / 'openbsd-version').read_text().strip() for p in (old, new)]
    if releases[0] == releases[1] or any('-' in r for r in releases):
        parser.error('supply two distinct release generations')
    os.environ['NIX_VM_ACCEL'] = 'kvm'
    work = Path(tempfile.mkdtemp(prefix='openbsd-upgrade-'))
    print(f'Test files: {work}', flush=True)
    state = work / 'state'

    def boot(name, extra=()):
        # Isolate the NIC before the kernel starts, including during rollback.
        network = ['-set', 'netdev.net0.restrict=on']
        return Guest(args.launcher.resolve(), state, work / (name + '.log'),
                     timeout=300, extra_args=['-cpu', 'host', *network, *extra])

    def closure(system):
        return set(subprocess.check_output(['nix-store', '-qR', system], text=True).splitlines())

    # The guest imports the update from a read-only virtio disk with its network down.
    archive = work / 'update.nar'
    with archive.open('wb') as output:
        subprocess.run(['nix-store', '--export', *sorted(closure(new) - closure(old))],
                       stdout=output, check=True)
        output.truncate((output.tell() + 511) // 512 * 512)
    disk = ['-drive', f'if=none,file={archive},format=raw,readonly=on,id=update',
            '-device', 'virtio-blk-pci,drive=update']
    with boot('old', disk) as guest:
        guest.run('ifconfig vio0 down')
        check_release(guest, old, releases[0], 'before')
        guest.run('echo retained > /root/release-test')
        guest.run('dd if=/dev/rsd1c bs=64k | nix-store --import > /dev/null', timeout=900)
        guest.run(f'! nixos-rebuild switch --store-path {new} > /tmp/release-switch.log 2>&1')
        guest.run("grep -Fq 'nixos-rebuild boot' /tmp/release-switch.log")
        guest.run(f'test "$(readlink -f /nix/var/nix/profiles/system)" = {old}')
        guest.run(f'nixos-rebuild boot --store-path {new}')
        guest.run(f'test "$(readlink -f /run/current-system)" = {old}')
    with boot('new') as guest:
        guest.run('ifconfig vio0 down')
        check_release(guest, new, releases[1], 'after')
        guest.run('test "$(cat /root/release-test)" = retained')
        guest.run('nixos-rebuild boot --rollback')
    with boot('rollback') as guest:
        guest.run('ifconfig vio0 down')
        check_release(guest, old, releases[0], 'rollback')
        guest.run('test "$(cat /root/release-test)" = retained')
    shutil.rmtree(work)
    print(f'PASS managed {releases[0]} -> {releases[1]} -> {releases[0]}')


if __name__ == '__main__':
    main()
