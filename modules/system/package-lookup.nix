{ nixbsd, publishedBootstrap }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # Pure flake evaluation can read these local sources by their content hash.
  source = input: ''
    (builtins.path {
        path = "${input.outPath}";
        name = "source";
        sha256 = "${input.narHash}";
      })'';
  bootstrapFile = builtins.toFile "openbsd-bootstrap.json" (
    builtins.unsafeDiscardStringContext (builtins.toJSON publishedBootstrap)
  );
  nixpkgs = pkgs.runCommand "nixpkgs-openbsd" { } ''
    mkdir "$out"
    # Preserve source imports such as <nixpkgs/lib>.
    shopt -s dotglob
    ln -s ${nixbsd.inputs.nixpkgs}/* "$out/"
    rm -f "$out/default.nix" "$out/flake.nix" "$out/flake.lock"
    mkdir "$out/nix-openbsd"
    cp -R ${../../overlays} "$out/nix-openbsd/overlays"
    cp ${bootstrapFile} "$out/bootstrap.json"
    cp -R ${../../pkgs} "$out/nix-openbsd/pkgs"
    ${lib.optionalString (
      config.openbsd.errata != null
    ) ''cp ${config.openbsd.errata} "$out/errata.json"''}
    cat > "$out/default.nix" <<'NIX'
    import ./nix-openbsd/pkgs/openbsd/package-set.nix {
      nixpkgs = ${source nixbsd.inputs.nixpkgs};
      nixbsdSource = ${source nixbsd};
      publishedBootstrap = builtins.fromJSON (builtins.readFile ./bootstrap.json);
      release = ${builtins.toJSON config.openbsd.release};
      errata = ${if config.openbsd.errata == null then "null" else "./errata.json"};
    }
    NIX
    cat > "$out/flake.nix" <<'NIX'
    { outputs = { self }: { legacyPackages.x86_64-openbsd = import ./default.nix {}; }; }
    NIX
  '';
in
{
  imports = [ "${nixbsd.inputs.nixpkgs}/nixos/modules/config/nix-flakes.nix" ];

  config = lib.mkIf config.nix.enable {
    nix.registry.nixpkgs.to = lib.mkDefault {
      type = "path";
      path = "${nixpkgs}";
    };
    nix.settings.nix-path = lib.mkDefault [ "nixpkgs=${nixpkgs}" ];
  };
}
