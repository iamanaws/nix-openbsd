{ lib, pkgs, ... }:
{
  environment.systemPackages = [ pkgs.openbsd.localeData ];
  environment.pathsToLink = [ "/share/locale" ];
  environment.variables.LC_CTYPE = lib.mkDefault "en_US.UTF-8";
  environment.etc.zoneinfo.source = "${pkgs.tzdata}/share/zoneinfo";

  # OpenBSD libc looks up locale and time zone data under /usr/share.
  system.activationScripts.openbsdLocale.text = ''
    if [ "''${NIXOS_ACTION:-}" != dry-activate ]; then
      mkdir -p /usr/share/locale/UTF-8
      ln -sfn /run/current-system/sw/share/locale/UTF-8/LC_CTYPE \
        /usr/share/locale/UTF-8/LC_CTYPE
      ln -sfnT /etc/zoneinfo /usr/share/zoneinfo
    fi
  '';
}
