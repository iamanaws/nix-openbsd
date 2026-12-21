{
  flakeRef ? "path:" + toString ../..,
  pkgs ? (builtins.getFlake flakeRef).legacyPackages.x86_64-openbsd,
  nonce ? "",
}:
let
  suffix = pkgs.lib.optionalString (nonce != "") "-${nonce}";
  pure = pkgs.buildGoModule {
    pname = "openbsd-go-pure${suffix}";
    version = "1";
    src = ./pure;
    vendorHash = null;
    env.CGO_ENABLED = 0;
    meta.mainProgram = "openbsd-go-pure";
    postCheck = ''
      test "$EUID" -ne 0
      "$GOPATH/bin/openbsd-go-pure" | grep -Fx 'Go openbsd/amd64: HÉLLO'
    '';
  };
  cgo = pkgs.buildGoModule {
    pname = "openbsd-go-cgo${suffix}";
    version = "1";
    src = ./cgo;
    vendorHash = null;
    nativeBuildInputs = [ pkgs.pkg-config ];
    buildInputs = [ pkgs.sqlite ];
    meta.mainProgram = "openbsd-go-cgo";
    postCheck = ''
      test "$EUID" -ne 0
      "$GOPATH/bin/openbsd-go-cgo" | grep -Fx 'SQLite through cgo: 42'
    '';
  };
  goTest =
    name: body:
    pkgs.runCommand name
      {
        nativeBuildInputs = [
          pkgs.go
          pkgs.stdenv.cc
        ];
      }
      (
        ''
          test "$EUID" -ne 0
          export GOCACHE="$TMPDIR/go-cache" GOPATH="$TMPDIR/go"
          export GOTOOLCHAIN=local GOPROXY=off GOSUMDB=off GOMAXPROCS="$NIX_BUILD_CORES"
        ''
        + body
      );
  standard = goTest "openbsd-go-standard-tests" ''
    mkdir -p "$out"
    set -o pipefail
    # Nix can run a build with a different group from the one in passwd.
    # Use the process credentials in TestCredentialNoSetGroups.
    testfile="$(go env GOROOT)/src/os/exec/exec_posix_test.go"
    patch --fuzz=0 -o "$TMPDIR/exec_posix_test.go" "$testfile" < ${./exec-credentials.patch}
    printf '{"Replace":{"%s":"%s"}}\n' "$testfile" "$TMPDIR/exec_posix_test.go" > overlay.json
    go test -overlay=overlay.json -short -p "$NIX_BUILD_CORES" -timeout 10m std 2>&1 | tee "$out/results.log"
  '';
  commands = goTest "openbsd-go-cmd-check" ''
    go test -short -p "$NIX_BUILD_CORES" -timeout 10m cmd/...
    touch "$out"
  '';
  application =
    pkgs.runCommand "openbsd-shfmt-checks"
      {
        nativeBuildInputs = [ pkgs.shfmt ];
      }
      ''
        shfmt --version
        printf 'if true;then echo hello;fi\n' | shfmt -ln posix > actual
        printf 'if true; then echo hello; fi\n' > expected
        diff -u expected actual
        shfmt -ln posix < actual > repeated
        cmp actual repeated
        touch "$out"
      '';
in
{
  inherit
    pure
    cgo
    standard
    commands
    application
    ;
  all = pkgs.linkFarm "openbsd-go-tests" {
    inherit
      pure
      cgo
      standard
      commands
      application
      ;
    inherit (pkgs) shfmt patchelf;
    toolchain = pkgs.go;
    bootstrap = pkgs.go.goBootstrap;
    go-source = pkgs.go.src;
    bootstrap-source = pkgs.go.goBootstrap.src;
    shfmt-source = pkgs.shfmt.src;
    shfmt-modules = pkgs.shfmt.goModules;
  };
}
