{ lib, pkgs, ... }:
{
  imports = [
    ../services
    ../system/locale.nix
  ];

  nixpkgs.overlays = [ (import ../../overlays/openbsd.nix) ];
  # Use the maintained caches; the inherited NixBSD cache no longer resolves.
  nixbsd.enableExtraSubstituters = false;
  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    substituters = lib.mkBefore [ "https://nix-openbsd.cachix.org" ];
    trusted-public-keys = [
      "nix-openbsd.cachix.org-1:IbN25q8l3NyIq8L16AWaJ1MNTxZRiYdzO5eYFQv1J+4="
    ];
    fallback = true;
  };
  environment.defaultPackages = lib.mkOptionDefault (
    map lib.lowPrio (
      with pkgs.openbsd;
      [
        netstat
        ping
        route
        traceroute
      ]
    )
  );
  fonts.fontconfig.enable = false;
  services.tempfiles.directories = {
    "/var/authpf".mode = "0700";
    "/var/db" = { };
  };
}
