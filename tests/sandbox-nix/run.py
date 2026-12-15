"""Run Nix self-hosting checks in a disposable OpenBSD sandbox VM."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import fixture_parser, run_sandbox


def main():
    args = fixture_parser(__doc__).parse_args()
    run_sandbox(args, 'sandbox-nix')


if __name__ == '__main__':
    main()
