#!/usr/bin/env bash
set -euo pipefail

tests=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
fork=$(cd "${1:?Pass the path to a NixBSD checkout}" && pwd)
shift
if [[ ! -r /dev/kvm || ! -w /dev/kvm ]]; then
  echo "The OpenBSD VM tests require KVM" >&2
  exit 1
fi
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/nix-openbsd-https.XXXXXXXX")
server_pid=
# shellcheck disable=SC2329
cleanup() {
  if [[ -n "$server_pid" ]]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  if [[ ${OPENBSD_VM_KEEP_TMP:-0} == 1 ]]; then
    echo "HTTPS fixture logs: $work_dir" >&2
  else
    rm -rf "$work_dir"
  fi
}
trap cleanup EXIT
nix build --impure --file "$tests" --argstr nixbsd "$fork" "$@" \
  --out-link "$work_dir/server" nixTestServer
nix build --impure --file "$tests" --argstr nixbsd "$fork" "$@" \
  --out-link "$work_dir/guest" vm
"$work_dir/server/bin/serve-nix-openbsd-fixtures" "$work_dir/ready" > "$work_dir/server.log" 2>&1 &
server_pid=$!
for _ in {1..100}; do
  [[ -e "$work_dir/ready" ]] && break
  if ! kill -0 "$server_pid" 2>/dev/null; then
    cat "$work_dir/server.log" >&2
    exit 1
  fi
  sleep 0.1
done
test -e "$work_dir/ready"

export OPENBSD_VM_RUNNER="$work_dir/guest/bin/run-nixbsd-openbsd-base-vm"
export OPENBSD_VM_TIMEOUT=${OPENBSD_VM_TIMEOUT:-600}
export OPENBSD_VM_PROBE="NIX_REMOTE=local smoke-test-nix-openbsd && NIX_REMOTE=daemon smoke-test-nix-openbsd && su - bestie -c 'NIX_REMOTE=daemon smoke-test-nix-openbsd' && printf 'NIX_%s_OK\\n' OPENBSD || printf 'NIX_%s_FAILED\\n' OPENBSD"
export OPENBSD_VM_SUCCESS_PATTERN=$'^NIX_OPENBSD_OK\r?$'
export OPENBSD_VM_FAILURE_PATTERN=$'^NIX_OPENBSD_FAILED\r?$'
bash "$fork/scripts/smoke-test-openbsd-vm.sh"
