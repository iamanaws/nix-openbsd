{
  lib,
  runCommand,
  stdenv,
  bash,
  sqlite,
  python3,
  curl,
  gitMinimal,
}:
let
  tools = [
    bash
    sqlite
    python3
    curl
    gitMinimal
  ];
  outputs = lib.concatMap (pkg: map (name: pkg.${name}) pkg.outputs) tools;
in
runCommand "openbsd-package-interop" { inherit (stdenv) disallowedRequisites; } ''
  env -i HOME="$PWD" PATH=${lib.makeBinPath tools} \
    bash --noprofile --norc -euo pipefail <<'SH'
  test "$EUID" -ne 0
  python3 -I - <<'PY'
  import sqlite3
  with sqlite3.connect("source.db") as db:
      db.execute("CREATE TABLE input (n INTEGER)")
      db.executemany("INSERT INTO input VALUES (?)", [(7,), (35,)])
  PY
  git init -q repo
  oid=$(curl -qfsS "file://$PWD/source.db" | git -C repo hash-object -w --stdin)
  git -C repo cat-file blob "$oid" > roundtrip.db
  test "$(sqlite3 roundtrip.db 'PRAGMA integrity_check; SELECT sum(n) FROM input;')" = $'ok\n42'
  python3 -I -c 'from pathlib import Path; assert Path("source.db").read_bytes() == Path("roundtrip.db").read_bytes()'
  SH

  # Keep every output in the closure checked by disallowedRequisites.
  printf '%s\n' ${lib.escapeShellArgs outputs} > "$out"
''
