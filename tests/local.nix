{ pkgs, flake }:
let
  inherit (pkgs) lib;
  catalogue = import ./suites.nix;
  generationScripts = lib.unique (lib.concatMap (suite: suite.scripts or [ ]) catalogue.manifest);

  # Include new top-level unittest modules without pulling in the VM suites.
  pythonFiles =
    dir:
    lib.fileset.unions (
      map (name: dir + "/${name}") (
        builtins.filter (lib.hasSuffix ".py") (builtins.attrNames (builtins.readDir dir))
      )
    );

  # Cache independent suites by the files they exercise. Configuration assertions
  # still evaluate against the whole flake, including on a cache hit.
  check =
    name:
    {
      files,
      tools,
      script,
    }:
    let
      src = lib.fileset.toSource {
        root = ../.;
        fileset = lib.fileset.unions files;
      };
    in
    pkgs.runCommand "openbsd-test-${name}"
      {
        nativeBuildInputs = [ pkgs.python3 ] ++ tools;
        env.PYTHONDONTWRITEBYTECODE = "1";
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        cd ${src}
        ${script}
        touch "$out"
      '';
in
assert builtins.all (path: (import path { inherit flake; }).passed) catalogue.configurations;
pkgs.linkFarm "openbsd-local-tests" (
  lib.mapAttrs check {
    runner = {
      files = [
        (pythonFiles ./.)
        (pythonFiles ../vm)
        ./generations/run.py
        (lib.fileset.unions (map (name: ./generations + "/${name}") generationScripts))
        (lib.fileset.fileFilter (file: file.hasExt "sh") ./.)
        ./native/run.py
        ./native/test-runner.py
        ../tools/errata/update.py
        ../pkgs/openbsd/releases.json
        ../pkgs/openbsd/errata
      ];
      tools = lib.optional (lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.signify) pkgs.signify;
      script = ''
        export OPENBSD_TEST_SUITES=${catalogue.manifestFile pkgs}
        shopt -s globstar dotglob
        for script in tests/**/*.sh; do bash -n "$script"; done
        python3 -m unittest discover -s tests -p 'test_*.py'
        python3 -m unittest discover -s vm -p 'test_*.py'
        python3 tests/native/test-runner.py
      '';
    };
    generations = {
      files = [
        ./generations/rebuild.py
        (lib.fileset.fileFilter (file: lib.hasPrefix "test_" file.name) ./generations)
        (lib.fileset.fileFilter (file: file.hasExt "sh") ../pkgs/openbsd/nixos-rebuild)
      ];
      tools = [ pkgs.jq ];
      script = ''
        python3 -m unittest discover -s tests/generations -p 'test_*.py'
      '';
    };
    snapshot = {
      files = [
        ./isolation/snapshot-copy.py
        ./isolation/snapshot-copy.cc
        ../pkgs/openbsd/nix/sandbox/nix-openbsd-sandbox.patch
      ];
      tools = [ pkgs.stdenv.cc ];
      script = ''
        python3 tests/isolation/snapshot-copy.py --cxx "$CXX"
      '';
    };
  }
)
