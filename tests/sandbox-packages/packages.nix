{
  flakeRef ? "path:" + toString ../..,
  pkgs ? (builtins.getFlake flakeRef).legacyPackages.x86_64-openbsd,
  nonce ? "",
  outside ? "",
  ports ? "[]",
  workflowsOnly ? false,
}:
let
  regular = {
    hello = {
      package = pkgs.hello;
      buildSystem = "Make";
    };
    fmt = {
      package = pkgs.fmt;
      buildSystem = "CMake";
    };
    inih = {
      package = pkgs.inih;
      buildSystem = "Meson";
    };
    markupsafe = {
      package = pkgs.python3Packages.markupsafe;
      buildSystem = "Python C extension";
    };
    shfmt = {
      package = pkgs.shfmt;
      buildSystem = "Go";
    };
    dbmate = {
      package = pkgs.dbmate;
      buildSystem = "Go/SQLite cgo";
    };
  };
  recipes =
    pkgs.lib.optionalAttrs (!workflowsOnly) regular // import ./workflows.nix { inherit pkgs; };
  guard = import ./recipe.nix {
    inherit
      pkgs
      nonce
      outside
      ports
      ;
  };
  packages = builtins.mapAttrs (
    name: recipe: recipe.package.overrideAttrs (guard.instrument name)
  ) recipes;
in
{
  inherit packages;
  metadata = builtins.mapAttrs (name: guard.metadata recipes.${name}.buildSystem) packages;
}
