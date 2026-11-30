{
  configuration ? /etc/nixos/configuration.nix,
  imageVariant ? null,
}:
let
  system = (import ./compat.nix).lib.mkNativeSystem { modules = [ configuration ]; };
  inherit (system.config.system) build;
in
if imageVariant == null then build.toplevel else build.images.${imageVariant}
