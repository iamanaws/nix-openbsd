{
  nixpkgs,
  nixbsdSource,
  seedMetadata,
}:
{
  system ? "x86_64-openbsd",
  config ? { },
  overlays ? [ ],
}:
assert system == "x86_64-openbsd";
let
  lib = import (nixpkgs + "/lib");
  # Match the VM's seed references: store outputs, without Linux build derivations.
  seed = lib.mapAttrsRecursive (
    _: value:
    if builtins.isString value && lib.hasPrefix "/nix/store/" value then
      let
        path = builtins.unsafeDiscardStringContext value;
      in
      builtins.appendContext path {
        "${path}" = {
          path = true;
        };
      }
    else
      value
  ) seedMetadata;
  nativePackages = import ./native-packages.nix {
    inherit nixpkgs;
    bootstrap = lib.mapAttrs (
      _: p:
      removeAttrs p [ "path" ]
      // {
        type = "derivation";
        outPath = p.path;
      }
    ) seed;
  };
  nativeNix = import ./native-nix.nix {
    pkgs = nativePackages;
    inherit nixbsdSource;
  };
in
import ./native-system-packages.nix {
  inherit
    nativeNix
    nixbsdSource
    config
    overlays
    ;
}
