"""Boot A, boot B, roll back to A, and recover A through the boot console."""

import re
import shlex
import shutil
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import FETCH, Guest, closure, fixture_parser, serve_payload, vm_workspace


def prepare(args, payload):
    settings = {
        "base": args.base_system,
        "a": args.system_a,
        "b": args.system_b,
        "suite": args.suite,
        "fixtures": args.fixtures,
        "live_only": int(args.live_only),
    }
    for script in args.plan["scripts"]:
        shutil.copy(Path(__file__).parent / script, payload)
    if args.suite == "doas":
        # GC can remove the fixture bundle before the rollback/recovery probes.
        settings["doas_tools"] = (args.fixtures / "coreutils").resolve(strict=True) / "bin"
    systems = [args.system_a, args.system_b, args.fixtures]
    with (payload / "phase.sh").open("w") as stream:
        for key, value in settings.items():
            print(f"{key}={shlex.quote(str(value))}", file=stream)
        print(f"required=({shlex.join(map(str, systems))})", file=stream)
        stream.write(Path(__file__).with_name("phase.sh").read_text())
    if not args.recovery_state:
        return sorted(closure(*systems) - closure(args.base_system))


def recover(guest, system):
    # The EFI console can drop input. Wait for each character's echo.
    for line in (f"set init {system}/bin/activate-init-native", f"boot {system}/kernel"):
        guest.expect(rb"boot>")
        for byte in line.encode():
            char = bytes([byte])
            for remaining in (2, 1, 0):
                guest.process.stdin.write(char)
                guest.process.stdin.flush()
                try:
                    guest.expect(re.escape(char), timeout=5, poll_interval=0.005)
                    break
                except TimeoutError:
                    if not remaining:
                        raise
        guest.send("")


def arguments(argv=None):
    parser, suites = fixture_parser(__doc__, "generation")
    parser.add_argument("--base-system", required=True, type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--live-only", action="store_true", help="test only installation and live updates")
    mode.add_argument("--recovery-state", type=Path, help="rerun only console recovery on a preserved test disk")
    args = parser.parse_args(argv)
    args.plan = suites[args.suite]
    if args.recovery_state and "recovery" not in args.plan["phases"]:
        parser.error(f"{args.suite} does not run console recovery")
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    for name in ("launcher", "base_system", "fixtures", "recovery_state"):
        if path := getattr(args, name):
            setattr(args, name, path.resolve(strict=True))
    args.system_a = (args.fixtures / "a").resolve(strict=True)
    args.system_b = (args.fixtures / "b").resolve(strict=True)
    return args


def phases(args):
    if args.recovery_state:
        return ["recovery"]
    steps = args.plan["phases"]
    return steps[: steps.index("a") + 1] if args.live_only else steps


def main():
    args = arguments()
    with vm_workspace("generations", args.keep) as work:
        state = args.recovery_state or work / "state"
        payload = work / "public"
        with serve_payload(payload, prepare(args, payload)) as url:
            for phase in phases(args):
                with Guest(args.launcher, state, work / f"{phase}.log", args.timeout, defer_login=True) as guest:
                    if phase == "recovery":
                        recover(guest, args.system_a)
                    guest.login()
                    guest.run(f"{FETCH} {url}/phase.sh -o /tmp/phase.sh && bash /tmp/phase.sh {phase} {url}")
                print(f"PASS {phase}", flush=True)
    print(
        "RECOVERY_PASS" if args.recovery_state else "LIVE_GENERATIONS_PASS" if args.live_only else "GENERATIONS_PASS",
        flush=True,
    )


if __name__ == "__main__":
    main()
