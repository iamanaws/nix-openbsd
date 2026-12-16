{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.newsyslog;
  configPath = "/etc/newsyslog.conf";
  newsyslog = lib.getExe' cfg.package "newsyslog";
in
{
  options.services.newsyslog = {
    enable = lib.mkEnableOption "OpenBSD newsyslog log rotation";

    package = lib.mkPackageOption pkgs [ "openbsd" "newsyslog" ] { };

    config = lib.mkOption {
      type = lib.types.lines;
      description = "Verbatim contents of newsyslog.conf(5).";
    };

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "0 * * * *";
      description = "Five-field cron schedule for hourly log rotation.";
    };

    createLogFiles = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "/var/log/messages"
        "/var/log/authlog"
        "/var/log/secure"
        "/var/log/daemon"
        "/var/log/maillog"
        "/var/log/xferlog"
        "/var/log/lpd-errs"
        "/var/cron/log"
      ];
      description = "Log files created at boot and activation. Existing contents are preserved.";
    };
  };

  config = lib.mkIf cfg.enable {
    openbsd.system.services.newsyslog_check = {
      files = lib.mkDefault [ "newsyslog.conf" ];
      check = lib.mkDefault ''${newsyslog} -n -f "$target${configPath}"'';
    };
    environment.etc."newsyslog.conf".text = cfg.config;
    environment.systemPackages = [
      cfg.package
      pkgs.gzip
    ];

    services = {
      cron.enable = lib.mkDefault true;
      cron.systemCronJobs = [
        "${cfg.schedule} root ${newsyslog} -f ${configPath}"
      ];

      tempfiles.directories = {
        "/var/log" = { };
        "/var/cron".mode = "0555";
      };
    };

    # The check service is a oneshot; live activation must also prepare new log files.
    system.activationScripts.newsyslog = {
      deps = [ "tempfiles" ];
      text = config.init.services.newsyslog-check.preStart;
    };

    init.services.newsyslog-check = {
      description = "Validate OpenBSD newsyslog configuration";
      dependencies = [ "FILESYSTEMS" ];
      before = [ "SERVERS" ];
      startType = "oneshot";
      path = [ pkgs.coreutils ];
      startCommand = [
        newsyslog
        "-n"
        "-f"
        configPath
      ];
      preStart = ''
        ${lib.concatMapStringsSep "\n" (path: ''
          if [ ! -e ${lib.escapeShellArg path} ]; then
            touch ${lib.escapeShellArg path}
            chown root:wheel ${lib.escapeShellArg path}
            chmod 0640 ${lib.escapeShellArg path}
          fi
        '') cfg.createLogFiles}
      '';
    };
  };
}
