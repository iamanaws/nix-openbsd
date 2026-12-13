{
  flakeRef ? "path:" + toString ../..,
  flake ? builtins.getFlake flakeRef,
}:
let
  base = flake.nixosConfigurations.openbsd-native;
  pkgs = base.pkgs;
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
        ||
          (file.hasExt "cc" || file.hasExt "py")
          && file.name != "run.py"
          && !(pkgs.lib.hasPrefix "snapshot-copy." file.name)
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
      sandboxPatch = ../../pkgs/openbsd/nix/sandbox/nix-openbsd-sandbox.patch;
      builderSource = pkgs.runCommand "nix-builder-source" { nativeBuildInputs = [ pkgs.patch ]; } ''
        mkdir -p unix/build
        cp ${pkgs.nix.src}/src/libstore/unix/build/unix-derivation-builder{.cc,-impl.hh} unix/build/
        patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/port/nix-openbsd-builder-pty.patch}
        patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/hardening/nix-openbsd-builder-helpers.patch}
        cp unix/build/unix-derivation-builder.cc "$out"
      '';
      processSource = pkgs.runCommand "nix-process-source" { nativeBuildInputs = [ pkgs.patch ]; } ''
        mkdir -p unix
        cp ${pkgs.nix.src}/src/libutil/unix/processes.cc unix/processes.cc
        patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/hardening/nix-openbsd-kill-user.patch}
        cp unix/processes.cc "$out"
      '';
      descriptorSource =
        pkgs.runCommand "nix-descriptor-source" { nativeBuildInputs = [ pkgs.patch ]; }
          ''
            mkdir -p unix
            cp ${pkgs.nix.src}/src/libutil/unix/file-descriptor.cc unix/file-descriptor.cc
            patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/port/nix-openbsd-closefrom.patch}
            cp unix/file-descriptor.cc "$out"
          '';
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
