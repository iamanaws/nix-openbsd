{ pkgs, lib, ... }:
let
  settings = name: {
    services.maintenance = {
      enable = true;
      daily = {
        schedule = "0 0 31 2 *";
        config = ''
          CALENDAR=0
          SUIDSKIP="/nix /tmp /var/tmp"
          echo native-${name}-daily-$(cat /var/lib/maintenance-test/token)
        '';
      };
      weekly = {
        schedule = "0 0 31 2 *";
        config = ''
          MAKEWHATISARGS=/var/lib/maintenance-test/man
          echo native-${name}-weekly-$(cat /var/lib/maintenance-test/token)
        '';
      };
      monthly = {
        schedule = "* * * * *";
        config = "echo native-${name}-monthly-$(cat /var/lib/maintenance-test/token)";
      };
    };
  };
  a = settings "a";
  b = settings "b";
in
{
  common = {
    services.smtpd.aliases = "root: bestie\npostmaster: root\nMAILER-DAEMON: postmaster\n";
    environment.etc."locate.rc".text = ''
      SEARCHPATHS=/var/lib/maintenance-test/locate
      PRUNEPATHS=""
    '';
    services.tempfiles.directories."/var/lib/maintenance-test".group = "root";
  };
  inherit a b;
  tools = { inherit (pkgs.openbsd) calendar locate; };
  variants = {
    invalid = [
      b
      { services.maintenance.daily.config = lib.mkForce "if then\n"; }
    ];
    invalid-schedule = [
      b
      { services.maintenance.daily.schedule = lib.mkForce "99 99 * * *"; }
    ];
    without-monthly = [
      a
      { services.maintenance.monthly.enable = false; }
    ];
    disabled = [ ];
  };
}
