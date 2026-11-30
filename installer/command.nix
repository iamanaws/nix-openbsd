{
  project ? (import ../compat.nix).outPath,
  pkgs ? (import ../compat.nix).inputs.nixbsd.inputs.nixpkgs.legacyPackages.${builtins.currentSystem},
}:
pkgs.writeShellApplication {
  name = "build-image";
  runtimeInputs = with pkgs; [
    nix
    jq
    coreutils
  ];
  text = builtins.replaceStrings [ "@expression@" ] [ "${project}/installer" ] (
    builtins.readFile ./build-image.sh
  );
}
