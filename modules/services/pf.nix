{
  config,
  checkConfig,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.pf;
  configPath = "/etc/pf.conf";
  pfctl = lib.getExe' cfg.package "pfctl";
  commonArgs = cfg.extraFlags ++ [
    "-f"
    configPath
  ];
in
{
  options.services.pf = {
    enable = lib.mkEnableOption "OpenBSD packet filter rules";

    package = lib.mkPackageOption pkgs [ "openbsd" "pfctl" ] { };

    config = lib.mkOption {
      type = lib.types.lines;
      description = "Verbatim contents of pf.conf(5).";
    };

    fingerprints = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Verbatim contents of pf.os(5), or empty when OS fingerprint matching is unused.";
    };

    enableFilter = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable PF while loading the configured ruleset.";
    };

    extraFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional command-line flags passed to pfctl.";
    };
  };

  config = lib.mkIf cfg.enable {
    openbsd = {
      system.services.pf = {
        files = lib.mkDefault [
          "pf.conf"
          "pf.os"
        ];
        check = lib.mkDefault (checkConfig {
          command = config.init.services.pf.startCommand;
          file = "pf.conf";
        });
      };
      rc = {
        conf.pf = cfg.enableFilter;
        services.pf.hooks.rc_configtest = ''
          rc_exec "''${daemon} -n ''${daemon_flags}"
        '';
        # pfctl loads kernel rules and exits; there is no daemon to signal.
        services.pf.shellVariables.rc_reload = false;
      };
    };
    environment = {
      etc."pf.conf".text = cfg.config;
      etc."pf.os".text = cfg.fingerprints;
      systemPackages = [ cfg.package ];
    };

    init.services.pf = {
      description = "Load OpenBSD packet filter rules";
      dependencies = [ "NETWORKING" ];
      before = [ "SERVERS" ];
      startType = "oneshot";
      startCommand = [ pfctl ] ++ commonArgs;
      preStart = ''
        ${lib.optionalString cfg.enableFilter "${pfctl} -e 2>/dev/null || true"}
      '';
    };
  };
}
