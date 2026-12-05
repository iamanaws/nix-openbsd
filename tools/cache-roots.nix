{
  flakeRef ? toString ../.,
  cross ? true,
  bootstrap ? true,
}:
let
  flake = builtins.getFlake flakeRef;
  native = flake.legacyPackages.x86_64-openbsd;
  inherit (native) lib;
  outputs =
    prefix: packages:
    lib.concatMapAttrs (
      name: package:
      lib.listToAttrs (
        map (
          output: lib.nameValuePair "${prefix}${name}.${output}" package.${output}.outPath
        ) package.outputs
      )
    ) packages;
  seeds = import (flake.outPath + "/pkgs/openbsd/native-bootstrap.nix") {
    pkgs = flake.nixosConfigurations.openbsd-base.pkgs;
  };
in
{
  roots =
    outputs "" flake.packages.x86_64-openbsd
    // outputs "openbsd." {
      inherit (native.openbsd)
        hexdump
        kbd
        ksh
        nologin
        vi
        whereis
        ;
    }
    // {
      # Keep the inputs used to assemble these environments, including their
      # bootstrap-stage tools, even when the finished outputs omit them.
      "build.perl-env" = (native.perl.withPackages (_: [ ])).inputDerivation.outPath;
      "build.libc" = native.stdenv.cc.libc.inputDerivation.outPath;
      "build.openssh.dev" = native.openssh.dev.outPath;
      "build.installShellFiles" = native.installShellFiles.outPath;
    }
    // lib.optionalAttrs cross (
      outputs "cross." (
        removeAttrs flake.packages.x86_64-linux [
          "builder-vm"
          "default"
          "minimal-vm"
          "native-nix"
          "native-nix-binary-tarball"
          "native-raw-image"
          "native-system"
          "native-system-image"
          "native-vm"
          "system-image"
          "toplevel"
          "vm"
        ]
      )
    );
  bootstrap = lib.optionalAttrs bootstrap (
    lib.concatMapAttrs (
      name: seed:
      lib.mapAttrs' (output: path: lib.nameValuePair "${name}.${output}" path) (
        lib.filterAttrs (_: value: builtins.isString value && lib.hasPrefix "/nix/store/" value) seed
      )
    ) seeds
  );
}
