{
  configuration ? /etc/nixos/configuration.nix,
  hostFlake ? null,
  hostName ? null,
  system ? builtins.currentSystem,
}:
let
  project = import ../compat.nix;
  host =
    if hostFlake == null then
      project.lib.mkNativeSystem { modules = [ configuration ]; }
    else
      (builtins.getFlake hostFlake).nixosConfigurations.${hostName};
in
(project.lib.mkNativeImages {
  configuration = host;
  inherit system;
}).rawInstaller
