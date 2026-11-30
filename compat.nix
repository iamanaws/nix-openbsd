let
  lock = builtins.fromJSON (builtins.readFile ./flake.lock);
  compat = lock.nodes.flake-compat.locked;
in
(import (builtins.fetchTarball {
  inherit (compat) url;
  sha256 = compat.narHash;
}) { src = ./.; }).outputs
