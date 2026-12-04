{
  nixpkgs,
  nixbsdSource,
  release,
  errata,
}:
import nixpkgs {
  localSystem = "x86_64-linux";
  crossSystem = "x86_64-openbsd";
  config = { };
  overlays = [
    (import (nixbsdSource + "/overlays/openbsd.nix"))
    (import (nixbsdSource + "/overlays/pkgs.nix"))
    (_: _: { openbsdRelease = release; })
    (import ../../overlays/nixbsd.nix)
    (import ./errata.nix { registryFile = errata; })
  ];
}
