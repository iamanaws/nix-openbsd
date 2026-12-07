{
  lib,
  stdenv,
  cmake,
  fmt,
  libevent,
  openssl,
  pkg-config,
  python3,
  sqlite,
  tmux,
  writeShellScript,
}:
let
  python = python3.withPackages (ps: [
    ps.cffi
    ps.setuptools
  ]);
  runtimeRoots = [
    sqlite
    tmux
    libevent
    fmt
    python
  ];
  testTmux = writeShellScript "test-openbsd-tmux" ''
    export PATH=${tmux}/bin:$PATH
    ${builtins.readFile ./tmux.sh}
  '';
in
stdenv.mkDerivation {
  name = "openbsd-package-checks";
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./CMakeLists.txt
      ./sqlite.c
      ./event.c
      ./fmt.cc
      ./python-stdlib.py
      ./cffi-consumer.py
    ];
  };
  strictDeps = true;
  inherit (stdenv) disallowedRequisites;

  nativeBuildInputs = [
    cmake
    pkg-config
    sqlite
    openssl
  ];
  buildInputs = [
    sqlite
    libevent
    fmt
  ];

  doCheck = true;
  checkPhase = ''
    runHook preCheck
    test "$(uname -s)" = OpenBSD
    test "$EUID" -ne 0
    export HOME="$TMPDIR/home"
    mkdir -p "$HOME"
    ./sqlite-consumer
    ./event-consumer
    ./fmt-consumer
    ${lib.getExe python} ../python-stdlib.py
    ${lib.getExe python} ../cffi-consumer.py
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    ln -s ${testTmux} "$out/test-tmux"
    printf '%s\n' "$EUID" > "$out/build-uid"
    printf '%s\n' ${lib.escapeShellArgs (map toString runtimeRoots)} > "$out/runtime-roots"
    touch "$out/passed"
    runHook postInstall
  '';
}
