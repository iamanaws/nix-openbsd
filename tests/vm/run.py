"""Test native packages in a fresh VM, optionally including public system updates."""
import argparse
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
from urllib.request import urlopen

from public_workflow import prepare_public_workflow

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import FETCH, Guest, closure, serve_payload


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def run_phase(work, phase, url, args):
    workflow = args.public_ref or args.system_workflow
    log = work / f'{phase}.log'
    http_port, ssh_port = free_port(), free_port()
    extra = ['-cpu', 'host'] if args.host_cpu else []
    with Guest(work / 'launcher', work / 'state', log, args.timeout, extra,
               defer_login=True, http_port=http_port, ssh_port=ssh_port) as guest:
        guest.login('bestie')
        guest.run('test "$(id -un)" = bestie')
        guest.logout()
        guest.login()
        if b'initial setsid() failed' in log.read_bytes():
            raise RuntimeError(f'Init failed to reuse the activation session; see {log}')
        if workflow or phase == 'fresh':
            probe = f'{FETCH} {url}/{phase}.sh -o /tmp/probe.sh && bash /tmp/probe.sh'
        else:
            probe = ("sha256sum -c /root/ssh-host-keys.sha256 && /etc/rc.d/nix_daemon check && "
                     "su -l bestie -c 'test -x development-test/result/bin/hello && development-test/result/bin/hello'")
        if phase == 'fresh':
            # Copying a local path exercises the same coroutine as a GitHub fetch.
            probe = '(ulimit -c 0; nix flake prefetch "path:$(mktemp -d)") && ' + probe
        guest.run(probe)
        if not workflow or phase == 'fresh':
            with urlopen(f'http://127.0.0.1:{http_port}/', timeout=10) as response:
                if b'NixBSD' not in response.read():
                    raise RuntimeError('Unexpected HTTP response')
        with socket.create_connection(('127.0.0.1', ssh_port), timeout=10) as ssh:
            if not ssh.recv(256).startswith(b'SSH-2.0-'):
                raise RuntimeError('Missing SSH banner')
        # Exercise shutdown as the regular console user.
        guest.logout()
        guest.login('bestie')
    console = log.read_bytes()
    # The inherited pre-stop hook may report an already-exited daemon.
    warnings = re.sub(rb'/etc/rc.d/nix_daemon: kill: [0-9]+: No such process\r?\n',
                      b'', console)
    for warning in (b'initial setsid() failed', b'Stack size hard limit',
                    b"client-specified setting 'trusted-public-keys'",
                    b"mkdir: cannot create directory '/var/run/dev.db'",
                    b'SUMMARY INFORMATION BAD', b'SALVAGE?',
                    b'hostname: sethostname: Operation not permitted',
                    b'cannot write random seed', b'/etc/rc.d/vmd: not found',
                    b'cannot open hd0a:/etc/random.seed',
                    b'random seed is being reused',
                    b'Use of uninitialized value', b'unknown root shell',
                    b'/etc/netstart: No such file',
                    b'openssl: generating isakmpd RSA keys... failed',
                    b'openssl: generating iked ECDSA keys... failed',
                    b'savecore: not found', b'vi.recover: not found',
                    b'No such process',
                    b'less: command not found',
                    b'WARNING: / was not properly unmounted'):
        if warning in warnings:
            raise RuntimeError(f'{phase}: unexpected warning {warning!r}')
    print(f'PASS {phase}: guest checks and SSH', flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source')
    parser.add_argument('--keep', action='store_true', help='keep test disks')
    parser.add_argument('--timeout', type=int, default=3600, help='seconds per guest phase')
    parser.add_argument('--public-ref', help='test a published flake without preloading sources')
    parser.add_argument('--system-workflow', action='store_true',
                        help='also test native builds, switching and rollback from this checkout')
    parser.add_argument('--raw-image', action='store_true', help='boot the raw disk export')
    parser.add_argument('--host-cpu', action='store_true', help='test with KVM and the host CPU')
    parser.add_argument('--builders', help='host image builders; an empty string builds locally')
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error('--timeout must be positive')
    if args.host_cpu or os.environ.get('NIX_VM_ACCEL') == 'kvm':
        if os.uname().machine != 'x86_64' or not os.access('/dev/kvm', os.R_OK | os.W_OK):
            parser.error('KVM requires an amd64 host with read and write access to /dev/kvm')
    work = Path(tempfile.mkdtemp(prefix='nixopenbsd-vm-test.'))
    print(f'Test files: {work}', flush=True)
    source = args.public_ref or f'path:{args.source}'
    build_options = [] if args.builders is None else ['--builders', args.builders]
    target = (['--impure', '--file', str(Path(args.source) / 'tests/targets.nix'),
               '--argstr', 'flakeRef', source, 'rawLauncher'] if args.raw_image else
              [f'{source}#native-vm'])
    subprocess.run(['nix', 'build', '--accept-flake-config', *target,
                    '--cores', '2', '--max-jobs', '1', '-o', str(work / 'launcher'), *build_options], check=True)
    # Serve only test inputs, behind a random path on the loopback interface.
    payload = work / 'public'
    payload.mkdir()
    if args.public_ref:
        paths = None
        expected = output('nix', 'eval', '--raw', f'{source}#native-system.outPath')
    else:
        # Supply the checkout and NixBSD; fetch their locked inputs normally.
        vm = json.loads(output('nix', 'eval', '--impure', '--json', '--file',
                               Path(args.source) / 'tests/targets.nix',
                               '--argstr', 'flakeRef', source, 'vmPaths'))
        expected = vm['system']
        paths = closure(*vm['sources'])
        project = 'path:' + vm['sources'][0]
        flake = shlex.quote(project)
        package_checks = f'''
 nix run --accept-flake-config {flake}#sqlite-utils -- --version
 nix run --accept-flake-config {flake}#python3 -- -c 'import locale, sqlite3, ssl, sys, urllib.request; assert locale.getencoding().lower() == "utf-8", locale.getencoding(); assert sys.stdout.encoding.lower() == "utf-8", sys.stdout.encoding; assert sqlite3.sqlite_version; request = urllib.request.Request("https://nix-openbsd.cachix.org/nix-cache-info", headers={{"User-Agent": "nix-openbsd-vm-test/1.0"}}); assert urllib.request.urlopen(request, timeout=30).status == 200'
 nix shell --accept-flake-config {flake}#python3 {flake}#sqlite-utils -c python3 /tmp/sqlite-utils.py
'''
        shutil.copyfile(Path(args.source) / 'tests/packages/sqlite-utils.py', payload / 'sqlite-utils.py')
        (payload / 'client.sh').write_text(f'''set -eu
 test "$(id -u)" -ne 0
 mkdir -p "$HOME/development-test"
 cd "$HOME/development-test"
 nix build --accept-flake-config {flake}#hello --out-link result
 test "$(./result/bin/hello)" = "Hello, world!"
 test "$(nix run --accept-flake-config {flake}#hello)" = "Hello, world!"
 test "$(nix run --offline --accept-flake-config {flake}#hello)" = "Hello, world!"
 nix run --accept-flake-config {flake}#jq -- -n '1 + 1' | grep '^2$'
 nix-store --verify-path "$(readlink -f result)"
 # Regular users must still be unable to add or replace the daemon's signing keys.
 nix-store --realise "$(readlink -f result)" --option trusted-public-keys untrusted-test-key 2> rejected-key.log
 grep -q 'restricted setting' rejected-key.log
{package_checks}
 echo USER_PACKAGE_PASS
''')
    if args.host_cpu:
        os.environ['NIX_VM_ACCEL'] = 'kvm'
    with serve_payload(payload, paths) as url:
        if args.public_ref:
            phases = prepare_public_workflow(payload, source, expected, url)
        else:
            phases = ('fresh', 'restart')
            setup = f'''set -euo pipefail
 test "$(readlink -f /run/current-system)" = {shlex.quote(expected)}
 # Require a cache download rather than a package preloaded in the image.
 if nix-store --check-validity {shlex.quote(vm['sqliteUtils'])} 2>/dev/null; then
   echo 'sqlite-utils was unexpectedly preloaded'
   exit 1
 fi
 mount | grep ' /boot/efi '
 mount | grep 'on /run type tmpfs'
 cmp /etc/ssl/cert.pem /etc/ssl/certs/ca-bundle.crt
 test "$(TZ=America/New_York date --date='2024-01-01 00:00 UTC' +%z)" = -0500
 test "$(TZ=America/New_York date --date='2024-07-01 00:00 UTC' +%z)" = -0400
 disklabel sd0
 # Service accounts must be locked, never silently given an empty password.
 awk -F: '$1 == "daemon" {{ if ($2 != "*") exit 1; found=1 }} END {{ if (!found) exit 1 }}' /etc/master.passwd
 test "$(wc -c < /etc/random.seed)" -ge 512
 for service in nix_daemon sshd dhcpleased httpd relayd cron syslogd; do
   /etc/rc.d/$service check
 done
 curl -fsS https://nix-openbsd.cachix.org/nix-cache-info
 curl --noproxy '*' -fsS {url}/source.nar | nix-store --import
 curl --noproxy '*' -fsS {url}/client.sh -o /tmp/client.sh
 chmod 755 /tmp/client.sh
 curl --noproxy '*' -fsS {url}/sqlite-utils.py -o /tmp/sqlite-utils.py
'''
            if args.system_workflow:
                phases = prepare_public_workflow(payload, project, expected, url, package_checks)
                fresh = payload / 'fresh.sh'
                fresh.write_text(setup + fresh.read_text())
            else:
                (payload / 'fresh.sh').write_text(setup + '''
 su -l bestie -c 'bash /tmp/client.sh'
 sha256sum /etc/ssh/ssh_host_*_key.pub > /root/ssh-host-keys.sha256
''')

        try:
            for phase in phases:
                run_phase(work, phase, url, args)
        finally:
            print(f'Logs: {work}', flush=True)
    if not args.keep:
        shutil.rmtree(work / 'state')
        shutil.rmtree(payload)
        (work / 'launcher').unlink()
    print('NATIVE_VM_PASS', flush=True)


if __name__ == '__main__':
    main()
