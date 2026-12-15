{
  flakeRef ? "path:" + toString ../..,
  flake ? builtins.getFlake flakeRef,
  workflowsOnly ? false,
}:
let
  base = flake.nixosConfigurations.openbsd-native;
  pkgs = base.pkgs;
  packages = (import ./packages.nix { inherit pkgs workflowsOnly; }).packages;
  inputs = builtins.mapAttrs (_: package: package.inputDerivation) packages;
in
assert pkgs.stdenv.buildPlatform.isOpenBSD;
assert base.config.nix.settings.sandbox == false;
assert base.config.nix.settings.sandbox-fallback == false;
assert builtins.all pkgs.lib.isDerivation (builtins.attrValues packages);
{
  passed = true;
  # Nixpkgs' inputDerivation retains complete build inputs without building the
  # package itself. Fresh outputs are requested only by the runtime suite.
  all = pkgs.linkFarm "openbsd-sandbox-package-inputs" (
    {
      inherit (pkgs) python3;
      inherit (pkgs.openbsd) ifconfig pfctl;
      source = flake.outPath;
      build-inputs = pkgs.linkFarm "openbsd-sandbox-package-build-inputs" inputs;
    }
    // pkgs.lib.optionalAttrs (!workflowsOnly) {
      inherit (pkgs) sqlite;
      cc = pkgs.stdenv.cc;
      libcxx = pkgs.lib.getLib pkgs.stdenv.cc.libcxx;
    }
  );
}
