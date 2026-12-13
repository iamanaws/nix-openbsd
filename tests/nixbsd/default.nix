# Exercise the standalone NixBSD fork, without the nix-openbsd overlays.
{ nixbsd }:
let
  fork = builtins.getFlake nixbsd;
  guest =
    module:
    (fork.nixosConfigurations.openbsd-base.extendModules {
      modules = [
        { nixpkgs.buildPlatform = "x86_64-linux"; }
        module
      ];
    }).config.system.build;
  nix = guest ./nix.nix;
in
{
  auth = (guest ./auth.nix).authTest;
  inherit (nix) vm nixTestServer;
  nativeNix =
    (import fork.inputs.nixpkgs {
      localSystem = "x86_64-openbsd";
      config = { };
      overlays = [ (import (fork + "/overlays/openbsd.nix")) ];
    }).nix;
}
