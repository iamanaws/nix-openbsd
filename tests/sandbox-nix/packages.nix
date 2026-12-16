{
  flakeRef ? "path:" + toString ../..,
  flake ? builtins.getFlake flakeRef,
  pkgs ? flake.legacyPackages.x86_64-openbsd,
  nonce ? "",
  outside ? "",
  ports ? "[]",
}:
let
  native = pkgs.nix.nativePackageSet;
  baseline = native.nixVersions.nix_2_36.overrideScope (
    import ../../pkgs/openbsd/nix-runtime-overrides.nix {
      nixbsdSource = flake.inputs.nixbsd;
    }
  );
  guard = import ../sandbox-packages/recipe.nix {
    inherit
      pkgs
      nonce
      outside
      ports
      ;
  };
  scope = baseline.overrideAllMesonComponents (final: guard.instrument final.pname);
  components = set: set.libs // { nix = set.nix-cli; };
  packages = components scope;
in
{
  inherit packages;
  baselineOutputs = builtins.mapAttrs (_: package: package.outPath) (components baseline);
  # Retain the existing component inputs. Using the fresh scope here would
  # build internal libraries during preparation, outside the test daemon.
  inputs = builtins.mapAttrs (_: package: package.inputDerivation) (components baseline);
  metadata = builtins.mapAttrs (_: guard.metadata "Meson") packages;
}
