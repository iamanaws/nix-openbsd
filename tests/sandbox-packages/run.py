"""Run fresh Nixpkgs package builds in a disposable OpenBSD sandbox VM."""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from guest import fixture_parser, run_sandbox


def main():
    parser = fixture_parser(__doc__)
    parser.add_argument('--workflows-only', action='store_true',
                        help='build only the five small tool/workflow projects')
    args = parser.parse_args()
    run_sandbox(args, 'sandbox-packages', ['--workflows-only'] if args.workflows_only else [])


if __name__ == '__main__':
    main()
