{
  nixpkgs,
  nixbsdSource,
  publishedBootstrap,
  release ? (import ./release.nix).default,
  errata ? ((import ./release.nix).get release).errata,
  seedMetadata ? import ./native-bootstrap.nix {
    pkgs = import ./cross-packages.nix {
      inherit
        nixpkgs
        nixbsdSource
        release
        errata
        ;
    };
  },
}:
{
  system ? "x86_64-openbsd",
  config ? { },
  overlays ? [ ],
}:
assert system == "x86_64-openbsd";
let
  lib = import (nixpkgs + "/lib");
  # Published bootstrap outputs are store inputs on the native builder.
  # Changed outputs keep their cross-build derivations.
  seed = lib.mapAttrsRecursive (
    keys: value:
    if
      builtins.isString value
      && lib.hasPrefix "${builtins.storeDir}/" value
      && value == lib.attrByPath keys null publishedBootstrap
    then
      let
        path = builtins.unsafeDiscardStringContext value;
      in
      builtins.appendContext path { "${path}".path = true; }
    else
      value
  ) seedMetadata;
  nativePackages = import ./native-packages.nix {
    inherit
      nixpkgs
      release
      errata
      seedMetadata
      ;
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
    errata
    overlays
    ;
}
