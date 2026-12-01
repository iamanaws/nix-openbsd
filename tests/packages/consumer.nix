{
  pkgs,
  disallowedRequisites,
  python,
}:
let
  runtimeRoots =
    (with pkgs; [
      sqlite
      tmux
      libevent
      fmt
    ])
    ++ [ python ];
  testTmux = pkgs.writeShellScript "test-openbsd-tmux" ''
    export PATH=${pkgs.tmux}/bin:$PATH
    ${builtins.readFile ./tmux.sh}
  '';
in
pkgs.stdenv.mkDerivation {
  name = "openbsd-package-checks";
  src = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [
      ./CMakeLists.txt
      ./sqlite.c
      ./event.c
      ./fmt.cc
      ./python-stdlib.py
      ./cffi-consumer.py
    ];
  };
  strictDeps = true;
  inherit disallowedRequisites;

  nativeBuildInputs =
    (with pkgs; [
      cmake
      pkg-config
      sqlite
      openssl
    ])
    ++ [ python ];
  buildInputs = with pkgs; [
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
    python3 ../python-stdlib.py
    python3 ../cffi-consumer.py
    runHook postCheck
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    ln -s ${testTmux} "$out/test-tmux"
    printf '%s\n' "$EUID" > "$out/build-uid"
    printf '%s\n' ${pkgs.lib.escapeShellArgs (map toString runtimeRoots)} > "$out/runtime-roots"
    touch "$out/passed"
    runHook postInstall
  '';
}
