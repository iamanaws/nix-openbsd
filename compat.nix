let
  lock = builtins.fromJSON (builtins.readFile ./flake.lock);
  nixbsd = lock.nodes.${lock.nodes.${lock.root}.inputs.nixbsd};
  compat = lock.nodes.${nixbsd.inputs.flake-compat}.locked;
  # A path flake may already be in the store with its .git directory.
  src =
    if builtins.dirOf (toString ./.) == builtins.storeDir && builtins ? currentSystem then
      { outPath = builtins.storePath ./.; }
    else
      ./.;
in
(import (builtins.fetchTarball {
  inherit (compat) url;
  sha256 = compat.narHash;
}) { inherit src; }).outputs
