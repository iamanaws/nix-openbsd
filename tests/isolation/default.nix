{
  flakeRef ? "path:" + toString ../..,
  flake ? builtins.getFlake flakeRef,
}:
let
  base = flake.nixosConfigurations.openbsd-native;
  inherit (base) pkgs;
  buildUsers = map (nr: "nixbld${toString nr}") (pkgs.lib.range 1 base.config.nix.nrBuildUsers);
  managed = import ./managed-systems.nix { inherit base; };
  probe =
    pkgs.runCommandCC "openbsd-isolation-exec-probe" { nativeBuildInputs = [ pkgs.python3 ]; }
      ''
        mkdir -p "$out/bin"
        $CC -UNDEBUG -Wall -Wextra -Werror ${./exec.c} -o "$out/bin/exec-probe"
        python3 -B ${./snapshot-copy.py} --cxx "$CXX" \
          --template ${./snapshot-copy.cc} --patch ${../../pkgs/openbsd/nix/sandbox/nix-openbsd-sandbox.patch}
      '';
  inputs = {
    inherit probe;
    tests = pkgs.lib.fileset.toSource {
      root = ./.;
      fileset = pkgs.lib.fileset.fileFilter (
        file:
        file.name == "build.nix"
        || file.hasExt "sh"
        || (
          file.hasExt "py"
          && !(builtins.elem file.name [
            "snapshot-copy.py"
            "prepare-helpers.py"
          ])
        )
      ) ./.;
    };
    inherit (pkgs)
      bash
      coreutils
      python3
      curl
      ;
    input = pkgs.writeText "isolation-read-only-input" "declared input\n";
  };
in
assert pkgs.stdenv.buildPlatform.isOpenBSD;
assert base.config.nix.settings.sandbox == false;
assert base.config.nix.settings.sandbox-fallback == false;
assert managed.passed;
assert builtins.all (
  name:
  base.config.users.users.${name}.group == name
  && base.config.users.users.${name}.class == "nixbld"
  && builtins.elem "nixbld" base.config.users.users.${name}.extraGroups
  && builtins.hasAttr name base.config.users.groups
) buildUsers;
{
  passed = true;
  all = pkgs.linkFarm "openbsd-isolation-tests" (
    inputs
    // {
      builder = pkgs.linkFarm "openbsd-isolation-builder-inputs" inputs;
      inherit (pkgs) go nix;
      managedSystems = managed.all;
      cc = pkgs.stdenv.cc;
      libcxx = pkgs.lib.getLib pkgs.stdenv.cc.libcxx;
      cases = pkgs.writeText "openbsd-isolation-cases.json" (builtins.toJSON (import ./cases.nix));
      helpers = import ./helpers.nix { inherit pkgs; };
      inherit (pkgs.openbsd)
        ifconfig
        route
        pwd_mkdb
        cap_mkdb
        pfctl
        ;
    }
  );
}
