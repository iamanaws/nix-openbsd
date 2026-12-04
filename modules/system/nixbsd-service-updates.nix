{ config, lib, ... }:
{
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
}
