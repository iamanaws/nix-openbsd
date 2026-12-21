"""Build native tools and packages through Nix in a disposable OpenBSD guest."""

import argparse
import os
import shlex
import shutil
import signal
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import FETCH, Guest, closure, cross_vm_env
from prepare import transfer


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("launcher", type=Path)
    parser.add_argument("recipes", type=Path)
    mode = parser.add_mutually_exclusive_group()
    for flag in ["--prepare-only", "--cxx", "--toolchain", "--nix", "--all"]:
        mode.add_argument(flag, dest="mode", action="store_const", const=flag)
    parser.add_argument("--state-dir", type=Path, help="Keep and reuse a test VM directory")
    args = parser.parse_args()
    work = (args.state_dir or Path(tempfile.mkdtemp(prefix="nixopenbsd-native."))).resolve()
    print(f"VM logs and disk: {work}", flush=True)
    timeout = int(os.environ.get("OPENBSD_VM_TIMEOUT", "86400"))
    env = cross_vm_env(work) | {
        # Direct I/O avoids host filesystem stalls during large guest writes.
        "QEMU_OPTS": (
            "-set drive.drive1.cache.direct=on "
            "-set drive.drive1.bps_rd=41943040 "
            "-set drive.drive1.bps_wr=20971520 " + os.environ.get("QEMU_OPTS", "")
        ),
    }
    paths = closure(args.recipes)
    export = args.mode == "--all"
    with (
        transfer(work, sorted(paths), export=export) as url,
        Guest(args.launcher, work, work / "console.log", timeout, env=env, echo=True, new_session=True) as guest,
    ):
        # The host launcher can share recipe inputs that aren't installed in the VM.
        guest.run(
            f"(set -o pipefail; {FETCH} {url}/paths | nix-store --check-validity --print-invalid --stdin | "
            f"curl --noproxy '*' -fsS --data-binary @- {url}/source.nar | nix-store --import)"
        )
        command = [args.recipes / "bin/test-openbsd-native"]
        if args.mode:
            command.append(args.mode)
        if export:
            command = ["env", f"NATIVE_EXPORT_URL={url}", *command]
        guest.run(
            "nix-store --realise --add-root /var/lib/native-test --indirect "
            f"{shlex.quote(str(args.recipes))} && {shlex.join(map(str, command))}"
        )
    if not args.state_dir and os.environ.get("OPENBSD_VM_KEEP_TMP") != "1":
        shutil.rmtree(work)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    main()
