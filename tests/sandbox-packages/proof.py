"""Build ordinary package recipes through an untrusted daemon client."""

import argparse
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from sandbox_builds import build_packages


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixtures", type=Path)
    parser.add_argument("timeout", type=int)
    parser.add_argument("--workflows-only", action="store_true")
    parser.add_argument(
        "--managed", action="store_true", help="use the running system daemon and its sandbox configuration"
    )
    args = parser.parse_args()
    fixtures = args.fixtures.resolve(strict=True)
    results = build_packages(fixtures, args.timeout, workflows_only=args.workflows_only, managed=args.managed)
    print("SANDBOX_PACKAGES_RESULT " + json.dumps(results), flush=True)
    print("SANDBOX_PACKAGES_RUNTIME_PASS", flush=True)


if __name__ == "__main__":
    main()
