{
  config,
  checkConfig,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.ripd;
  configPath = "/etc/ripd.conf";
  ripd = lib.getExe' cfg.package "ripd";
in
{
  options.services.ripd = {
    enable = lib.mkEnableOption "OpenBSD ripd";

    package = lib.mkPackageOption pkgs [ "openbsd" "ripd" ] { };

    controlPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.openbsd.ripctl;
      defaultText = lib.literalExpression "pkgs.openbsd.ripctl";
      description = "The OpenBSD ripctl package to install.";
    };

    config = lib.mkOption {
      type = lib.types.lines;
      description = "Verbatim contents of ripd.conf(5).";
    };

    extraFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional command-line flags passed to ripd.";
    };
  };

  config = lib.mkIf cfg.enable {
    openbsd.system.services.ripd.check = lib.mkDefault (checkConfig {
      command = config.init.services.ripd.startCommand;
      file = "ripd.conf";
      private = true;
    });
    environment.etc."ripd.conf" = {
      text = cfg.config;
      mode = "0600";
    };
    environment.systemPackages = [
      cfg.package
      cfg.controlPackage
    ];

    users.users._ripd = {
      uid = 88;
      isSystemUser = true;
      group = "_ripd";
      home = "/var/empty";
      description = "OpenBSD RIP daemon";
    };
    users.groups._ripd.gid = 88;

    services.tempfiles.directories = {
      "/var/empty".mode = "0555";
      "/var/run" = { };
    };

    # ripd accepts SIGHUP but does not reconfigure.
    openbsd.rc.services.ripd.shellVariables.rc_reload = lib.mkDefault false;

    init.services.ripd = {
      description = "OpenBSD RIP daemon";
      dependencies = [ "NETWORKING" ] ++ lib.optional config.services.pf.enable "pf";
      before = [ "SERVERS" ];
      startType = "forking";
      path = [ pkgs.coreutils ];
      startCommand = [
        ripd
        "-f"
        configPath
      ]
      ++ cfg.extraFlags;
      preStart = ''
        rm -f /var/run/ripd.sock*
        ${ripd} -n -f ${configPath} ${lib.escapeShellArgs cfg.extraFlags}
      '';
    };
  };
}
