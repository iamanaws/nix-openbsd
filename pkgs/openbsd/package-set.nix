{
  nixpkgs,
  nixbsdSource,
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
  nativePackages = import ./native-packages.nix {
    inherit nixpkgs release errata;
    # Keep the cross derivations so Nix only fetches seed outputs when a build needs them.
    bootstrap = builtins.mapAttrs (
      _: p:
      removeAttrs p [ "path" ]
      // {
        type = "derivation";
        outPath = p.path;
      }
    ) seedMetadata;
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
