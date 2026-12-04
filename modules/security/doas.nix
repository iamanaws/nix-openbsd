{ nixpkgs }:
{
  config,
  lib,
  pkgs,
  ...
}:
{
  # Reuse the NixOS options and rules; the native binary uses BSD authentication.
  imports = [ "${nixpkgs}/nixos/modules/security/doas.nix" ];

  security.doas.package = lib.mkDefault pkgs.openbsd.doas;

  openbsd.system.services.doas_check = lib.mkIf config.security.doas.enable {
    files = lib.mkDefault [ "doas.conf" ];
    check = lib.mkDefault "${lib.getExe' config.security.doas.package "doas"} -C \"$target/etc/doas.conf\"";
  };

  init.services = lib.mkIf config.security.doas.enable {
    doas-check = {
      description = "Validate doas permissions";
      dependencies = [ "FILESYSTEMS" ];
      before = [ "LOGIN" ];
      startType = "oneshot";
      startCommand = [
        (lib.getExe' config.security.doas.package "doas")
        "-C"
        "/etc/doas.conf"
      ];
    };
  };
}
