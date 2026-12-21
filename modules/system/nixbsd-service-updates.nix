{ config, lib, ... }:
let
  postgres = config.services.postgresql;
  redisServers = lib.mapAttrs' (
    instance: lib.nameValuePair ("redis" + lib.optionalString (instance != "") "_${instance}")
  ) (lib.filterAttrs (_: server: server.enable) config.services.redis.servers);
in
{
  # rc.subr identifies each instance by its original command line and config path.
  options.services.redis.servers = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        config.settings.set-proc-title = lib.mkDefault false;
      }
    );
  };

  config = {
    init.services.dbus = lib.mkIf config.services.dbus.enable {
      # The bus drops privileges after binding its socket in a root-owned directory.
      postStop = ''
        if ! rc_check; then
          rm -f /run/dbus/system_bus_socket /run/dbus/pid
        fi
      '';
    };

    init.services.postgresql = lib.mkIf postgres.enable {
      # initdb drops privileges and needs a working directory it can traverse.
      preStart = lib.mkBefore "cd /";
      # Give the inherited readiness loop the same process match as rc_check.
      postStart = lib.mkBefore ''
        MAINPID=$(pgrep -T "$daemon_rtable" -xf "$pexp")
      '';
    };

    services.tempfiles.directories = lib.mkMerge (
      [
        (lib.mkIf config.services.dbus.enable {
          "/run/dbus" = { };
          "/var/lib/dbus" = { };
        })
        (lib.mkIf postgres.enable {
          ${postgres.dataDir} = {
            user = "postgres";
            group = "postgres";
            mode = "0700";
          };
        })
      ]
      ++ lib.mapAttrsToList (
        name: server:
        let
          dir = {
            inherit (server) user group;
            mode = "0750";
          };
        in
        {
          "/run/${name}" = dir;
          "/var/lib/${name}" = dir;
        }
      ) redisServers
    );

    openbsd.rc.services = lib.mapAttrs (name: _: {
      # Run the inherited preparation script as the owner of these directories.
      hooks.rc_pre = lib.mkForce ''
        rc_exec ${lib.escapeShellArg "set -e; umask 077; ${config.init.services.${name}.preStart}"}
      '';
    }) redisServers;

    openbsd.system.services = {
      nix_daemon.files = lib.mkDefault [
        "nix/nix.conf"
        "nix/machines"
      ];
      dbus.files = lib.mkDefault [ "dbus-1" ];
      polkit.files = lib.mkDefault [ "polkit-1" ];
      fcron.files = lib.mkDefault [
        "fcron.conf"
        "fcron.allow"
        "fcron.deny"
      ];
      dhcpcd.files = lib.mkDefault [
        "dhcpcd.conf"
        "dhcpcd.exit-hook"
      ];
      display_manager.files = lib.mkDefault [
        "sddm.conf"
        "lightdm"
        "X11"
      ];
      nginx = lib.mkIf config.services.nginx.enable {
        files = lib.mkDefault [ "nginx" ];
        reload = lib.mkDefault config.services.nginx.enableReload;
        check = lib.mkDefault (
          let
            command = config.init.services.nginx.startCommand;
            argument =
              arg:
              if arg == "/etc/nginx/nginx.conf" then
                ''"$target/etc/nginx/nginx.conf"''
              else
                lib.escapeShellArg arg;
          in
          lib.optionalString
            (command != [ ] && builtins.head command == lib.getExe' config.services.nginx.package "nginx")
            ''
              # rc_pre creates the directories nginx -t needs on its first start.
              if [ "''${service_action:-reload}" != start ]; then
                ${lib.concatMapStringsSep " " argument command} -t
              fi
            ''
        );
      };
      sshd = lib.mkIf config.services.openssh.enable {
        files = lib.mkDefault [
          "ssh/sshd_config"
          "ssh/sshd_config.d"
        ];
        check = lib.mkDefault ''
          # rc_pre creates newly declared host keys when starting the listener.
          flag=-t
          case "''${service_action:-reload}" in start|restart) flag=-G ;; esac
          ${lib.getExe' config.programs.ssh.package "sshd"} "$flag" -f "$target/etc/ssh/sshd_config" >/dev/null
        '';
        reload = lib.mkDefault true;
      };
    };
  };
}
