{ pkgs, project }:
let
  inherit (pkgs) lib;
  python = pkgs.python3.withPackages (p: [ p.pexpect ]);
  script = pkgs.replaceVars ./with-builder.py {
    inherit project;
    system = pkgs.stdenv.hostPlatform.system;
    tools = lib.makeBinPath [
      pkgs.nix
      pkgs.openssh
    ];
  };
  cacheSettings = lib.concatStringsSep "\n" (
    lib.mapAttrsToList (
      name: values: "${name} = ${lib.concatStringsSep " " values}"
    ) (import ../flake.nix).nixConfig
  );
in
pkgs.writeShellApplication {
  name = "with-builder";
  runtimeInputs = [
    (pkgs.callPackage ../pkgs/openbsd/nixos-rebuild/package.nix { inherit project; })
  ];
  text = ''
        export NIX_CONFIG="''${NIX_CONFIG-}
    ${cacheSettings}"
        exec ${python.interpreter} ${script} "$@"
  '';
}
