{
  config,
  checkConfig,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.ospfd;
  configPath = "/etc/ospfd.conf";
  ospfd = lib.getExe' cfg.package "ospfd";
in
{
  options.services.ospfd = {
    enable = lib.mkEnableOption "OpenBSD ospfd";

    package = lib.mkPackageOption pkgs [ "openbsd" "ospfd" ] { };

    controlPackage = lib.mkOption {
      type = lib.types.package;
      default = pkgs.openbsd.ospfctl;
      defaultText = lib.literalExpression "pkgs.openbsd.ospfctl";
      description = "The OpenBSD ospfctl package to install.";
    };

    config = lib.mkOption {
      type = lib.types.lines;
      description = "Verbatim contents of ospfd.conf(5).";
    };

    extraFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional command-line flags passed to ospfd.";
    };
  };

  config = lib.mkIf cfg.enable {
    openbsd.system.services.ospfd.check = lib.mkDefault (checkConfig {
      command = config.init.services.ospfd.startCommand;
      file = "ospfd.conf";
      private = true;
    });
    environment.etc."ospfd.conf" = {
      text = cfg.config;
      mode = "0600";
    };
    environment.systemPackages = [
      cfg.package
      cfg.controlPackage
    ];

    users.users._ospfd = {
      uid = 85;
      isSystemUser = true;
      group = "_ospfd";
      home = "/var/empty";
      description = "OpenBSD OSPF daemon";
    };
    users.groups._ospfd.gid = 85;

    services.tempfiles.directories = {
      "/var/empty".mode = "0555";
      "/var/run" = { };
    };

    init.services.ospfd = {
      description = "OpenBSD OSPF daemon";
      dependencies = [ "NETWORKING" ] ++ lib.optional config.services.pf.enable "pf";
      before = [ "SERVERS" ];
      startType = "forking";
      path = [ pkgs.coreutils ];
      startCommand = [
        ospfd
        "-f"
        configPath
      ]
      ++ cfg.extraFlags;
      preStart = ''
        rm -f /var/run/ospfd.sock*
        ${ospfd} -n -f ${configPath} ${lib.escapeShellArgs cfg.extraFlags}
      '';
    };
  };
}
