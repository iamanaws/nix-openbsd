{
  configuration ? /etc/nixos/configuration.nix,
}:
let
  lock = builtins.fromJSON (builtins.readFile ./flake.lock);
  compat = lock.nodes.flake-compat.locked;
  project = import (builtins.fetchTarball {
    inherit (compat) url;
    sha256 = compat.narHash;
  }) { src = ./.; };
in
(project.outputs.lib.mkNativeSystem { modules = [ configuration ]; }).config.system.build.toplevel
