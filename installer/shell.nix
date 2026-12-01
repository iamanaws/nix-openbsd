let
  project = import ../compat.nix;
  pkgs = project.inputs.nixbsd.inputs.nixpkgs.legacyPackages.${builtins.currentSystem};
  args = {
    inherit pkgs;
    project = project.outPath;
  };
in
pkgs.mkShell {
  packages = [
    (import ./command.nix args)
    (pkgs.callPackage ../pkgs/openbsd/nixos-rebuild/package.nix { inherit (args) project; })
    (import ../vm/with-builder.nix args)
  ];
}
