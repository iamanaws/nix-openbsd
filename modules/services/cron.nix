{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.cron;
  cron = lib.getExe' cfg.package "cron";
in
{
  options.services.cron = {
    enable = lib.mkEnableOption "OpenBSD cron";

    package = lib.mkPackageOption pkgs [ "openbsd" "cron" ] { };

    controlPackage = lib.mkPackageOption pkgs [ "openbsd" "cronctl" ] {
      nullable = true;
      default =
        if pkgs.openbsd ? cronctl then
          [
            "openbsd"
            "cronctl"
          ]
        else
          null;
      extraDescription = "Set to null to use cron's automatic reload without pre-activation validation.";
    };

    crontabPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.openbsd.crontab;
      defaultText = lib.literalExpression "pkgs.openbsd.crontab";
      description = "The OpenBSD crontab package to install.";
    };

    systemCronJobs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "0 * * * * root echo hourly" ];
      description = "Raw entries for the system crontab.";
    };

    extraFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional command-line flags passed to cron.";
    };
  };

  config = lib.mkIf cfg.enable {
    openbsd.system.services.cron = {
      files = lib.mkDefault [
        "crontab"
        "daily"
        "weekly"
        "monthly"
        "daily.local"
        "weekly.local"
        "monthly.local"
        "mail.rc"
        "mtree/special"
        "changelist"
      ];
      check = lib.mkDefault (
        lib.optionalString (
          cfg.controlPackage != null
        ) "${lib.getExe' cfg.controlPackage "cronctl"} check \"$target/etc/crontab\"\n"
        + ''
          for maintenance_file in daily weekly monthly daily.local weekly.local monthly.local; do
            [ ! -e "$target/etc/$maintenance_file" ] || ${lib.getExe pkgs.oksh} -n "$target/etc/$maintenance_file" || exit $?
          done
        ''
      );
      reload = lib.mkDefault true;
    };
    environment = {
      # Cron rejects symlinks and compares mtimes, which are fixed in the store.
      etc."crontab".mode = "0600";
      etc."crontab".text = ''
        SHELL=/bin/sh
        PATH=/run/current-system/sw/bin:/bin:/usr/bin

        ${lib.concatStringsSep "\n" cfg.systemCronJobs}
      '';

      systemPackages = [
        cfg.package
        cfg.crontabPackage
      ]
      ++ lib.optional (cfg.controlPackage != null) cfg.controlPackage;
    };

    users.groups.crontab.gid = 66;

    # Keep cron running so configuration updates do not rerun @reboot jobs.
    openbsd.rc.services.cron.hooks.rc_reload =
      if cfg.controlPackage != null then
        ''
          ${lib.getExe' cfg.controlPackage "cronctl"} reload
        ''
      else
        ''
          # Cron notices the changed crontab at its next minute check.
          :
        '';

    services.tempfiles.directories = {
      "/var/cron".mode = "0555";
      "/var/cron/atjobs" = {
        mode = "1770";
        group = "crontab";
      };
      "/var/cron/tabs" = {
        mode = "1730";
        group = "crontab";
      };
      "/var/run" = { };
    };

    init.services.cron = {
      description = "OpenBSD cron daemon";
      dependencies = [ "FILESYSTEMS" ] ++ lib.optional (config.services.smtpd.enable or false) "smtpd";
      before = [ "SERVERS" ];
      startType = "forking";
      path = [ pkgs.coreutils ];
      startCommand = [ cron ] ++ cfg.extraFlags;
      preStart = ''
        rm -f /var/run/cron.sock
      '';
    };
  };
}
