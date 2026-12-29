# OpenBSD integration fixes kept here until they can be tested upstream.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.networking;
  interfaces = builtins.attrValues cfg.interfaces;
  mtuInterfaces = builtins.filter (i: i.mtu != null) interfaces;
  hasStaticIPv6 = lib.any (i: i.ipv6.addresses != [ ]) interfaces;
  gateway = cfg.defaultGateway6;
  hasGateway = gateway != null && gateway.address != "";
  dhcp = cfg.dhcpcd.enable && (cfg.useDHCP || lib.any (i: i.useDHCP == true) interfaces);
  networkPostStart = config.init.services.network_interfaces.postStart;
  networkOptions = pkgs.writeShellScript "openbsd-network-options" ''
    set -e
    ${lib.optionalString (mtuInterfaces != [ ]) "install -d -m 0700 /run/.openbsd-mtu"}
    ${lib.concatMapStringsSep "\n" (i: ''
      interface=${lib.escapeShellArg i.name}
      if [ ! -e "/run/.openbsd-mtu/$interface" ]; then
        current=$(${lib.getExe' pkgs.openbsd.ifconfig "ifconfig"} "$interface")
        printf '%s\n' "$current" | ${lib.getExe' pkgs.gawk "awk"} 'NR == 1 { print $NF }' > "/run/.openbsd-mtu/$interface"
      fi
      ${lib.getExe' pkgs.openbsd.ifconfig "ifconfig"} ${lib.escapeShellArg i.name} mtu ${toString i.mtu}
    '') mtuInterfaces}
    ${lib.optionalString hasGateway (
      let
        args = lib.escapeShellArgs (
          [
            "-inet6"
            "default"
            gateway.address
          ]
          ++ lib.optionals (gateway.interface != null) [
            "-ifp"
            gateway.interface
          ]
          ++ lib.optionals (gateway.metric != null) [
            "-priority"
            (toString gateway.metric)
          ]
        );
      in
      ''
        ${lib.getExe' pkgs.openbsd.route "route"} -n add ${args} ||
          ${lib.getExe' pkgs.openbsd.route "route"} -n change ${args}
      ''
    )}
    ${lib.optionalString hasStaticIPv6 ''
      # Match netstart(8): allow IPv6 Duplicate Address Detection to finish
      # before daemons bind their configured listen addresses.
      count=0
      while [ "$count" -lt 10 ] && [ "$(${lib.getExe pkgs.openbsd.sysctl} -n net.inet6.ip6.dad_pending)" != 0 ]; do
        sleep 1
        count=$((count + 1))
      done
    ''}
  '';
in
{
  imports = [
    ../programs/ksh.nix
    ../security/wxneeded.nix
    ../security/ca.nix
    ./nix-build-users.nix
    ./service-updates.nix
    ./tempfiles.nix
    ../services/dhcpleased.nix
    ../services/resolvd.nix
    ../services/slaacd.nix
  ];
  options.console.keyMap = lib.mkOption {
    type = lib.types.nullOr (lib.types.strMatching "[a-z0-9]+([.][a-z0-9]+)*");
    default = null;
    example = "us";
    description = "OpenBSD console keyboard encoding, as accepted by kbd(8).";
  };
  # A null password becomes an empty field in the BSD account writer.
  # Accounts without an explicit password must start locked.
  options.users.users = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { config, name, ... }: {
          config.initialHashedPassword = lib.mkOverride 1100 "*";
          # Prefer nologin to the inherited per-account Bash default.
          config.shell = lib.mkIf (name != "root" && !config.isNormalUser && !config.useDefaultShell) (
            lib.mkOverride 1400 (lib.getExe pkgs.openbsd.nologin)
          );
        }
      )
    );
  };
  config = lib.mkIf pkgs.stdenv.hostPlatform.isOpenBSD {
    programs.ksh.enable = lib.mkDefault true;
    # Prefer ksh to the Bash module's default login shell.
    users.defaultUserShell = lib.mkIf config.programs.ksh.enable (
      lib.mkOverride 990 config.programs.ksh.package
    );
    users.classes.default.settings.coredumpsize = lib.mkOverride 990 {
      cur = "0B";
      max = "infinity";
    };
    environment = {
      systemPackages = [
        pkgs.openbsd.nologin
        pkgs.openbsd.rcctl
      ];
      etc = {
        "ksh.kshrc".source = pkgs.runCommand "ksh.kshrc" { } ''
          cp ${pkgs.openbsd.source}/etc/ksh.kshrc "$out"
        '';
        # The base configuration forces serial-only logins. Restore the standard
        # amd64 terminals when the boot console is the keyboard and display.
        ttys.text = lib.mkIf (config.boot.loader.stand-openbsd.console == "pc0") (
          lib.mkOverride 40 (
            lib.optionalString config.services.getty.enabled (
              let
                getty = lib.getExe config.services.getty.package;
              in
              ''
                # name  getty                         type    status
                console "${getty} std.9600" vt220   off secure
                ttyC0   "${getty} std.9600" vt220   on  secure
                ttyC1   "${getty} std.9600" vt220   on  secure
                ttyC2   "${getty} std.9600" vt220   on  secure
                ttyC3   "${getty} std.9600" vt220   on  secure
                ttyC4   "${getty} std.9600" vt220   off secure
                ttyC5   "${getty} std.9600" vt220   on  secure
                ttyC6   "${getty} std.9600" vt220   off secure
                ttyC7   "${getty} std.9600" vt220   off secure
                ttyC8   "${getty} std.9600" vt220   off secure
                ttyC9   "${getty} std.9600" vt220   off secure
                ttyCa   "${getty} std.9600" vt220   off secure
                ttyCb   "${getty} std.9600" vt220   off secure
                tty00   "${getty} std.9600" unknown off
                tty01   "${getty} std.9600" unknown off
                tty02   "${getty} std.9600" unknown off
                tty03   "${getty} std.9600" unknown off
                tty04   "${getty} std.9600" unknown off
                tty05   "${getty} std.9600" unknown off
                tty06   "${getty} std.9600" unknown off
                tty07   "${getty} std.9600" unknown off
              ''
            )
          )
        );
        # mount finds filesystem helpers through PATH before the login environment exists.
        "rc".text = lib.mkBefore ''
          export PATH="${lib.makeBinPath config.system.fsPackages}:$PATH"
          # Record boot defaults before rc loads sysctl.conf or sets interface MTUs.
          ${lib.getExe' pkgs.coreutils "rm"} -rf /run/.openbsd-sysctl /run/.openbsd-mtu
          if [ -r /etc/sysctl.conf ]; then
            ${lib.getExe' pkgs.coreutils "install"} -d -m 0700 /run/.openbsd-sysctl
            while IFS='=' read -r key value; do
              case "$key" in ""|*[!a-zA-Z0-9_.-]*) continue ;; esac
              if initial=$(${lib.getExe pkgs.openbsd.sysctl} -n "$key"); then
                printf '%s\n' "$initial" > "/run/.openbsd-sysctl/$key"
              fi
            done < /etc/sysctl.conf
          fi
        '';
        # dev_mkdb creates dev.db as a file. Only its parent directory is needed here.
        "rc".source = lib.mkForce (
          pkgs.writeText "rc" (
            lib.replaceStrings [ "mkdir -p /var/run/dev.db   # make su work" ] [ "mkdir -p /var/run" ]
              config.environment.etc."rc".text
          )
        );
      };
    };
    system.activationScripts = {
      # Older installations have a real /bin. OpenBSD lacks mv --exchange,
      # so preserve that directory and atomically update only its shell link.
      binsh.text = lib.mkForce (
        lib.optionalString config.environment.createBinSh ''
          mkdir -p -m 0755 /usr/bin
          ln -sfnT "${config.environment.binsh}" /usr/bin/.sh.tmp
          mv -Tf /usr/bin/.sh.tmp /usr/bin/sh
          if [ -d /bin ] && [ ! -L /bin ]; then
            ln -sfnT /usr/bin/sh /bin/.sh.tmp
            mv -Tf /bin/.sh.tmp /bin/sh
          else
            ln -sfnT usr/bin /.bin.tmp
            mv -Tf /.bin.tmp /bin
          fi
        ''
      );
      # rc handles editor recovery at boot. Prepare its directory on first activation too.
      vi-recovery = {
        deps = [ "tempfiles" ];
        text = ''
          if [ ! -d /tmp/vi.recover ] || [ ! -O /tmp/vi.recover ] || [ -L /tmp/vi.recover ]; then
            ${pkgs.openbsd.vi.recover}/libexec/vi.recover
          fi
        '';
      };
      # pwd_mkdb validates root's shell before the rest of /etc is activated.
      users.text = lib.mkBefore ''
        if [ "''${NIXOS_ACTION:-}" != dry-activate ]; then
          ln -sfn ${config.environment.etc."shells".source} /etc/shells
        fi
      '';
    };
    system.build.openbsdNetworkOptions = networkOptions;
    # Activation checks root before mounting it writable. rc must not fsck it again.
    fileSystems."/".noCheck = true;
    virtualisation.vmVariant.virtualisation.fileSystems."/".noCheck = true;
    # Without a ruleset, rc leaves its temporary outbound block rules active.
    openbsd.rc.conf.pf = lib.mkDefault false;
    openbsd.rc.services = lib.mkMerge [
      {
        # Publish the wrapper directory only after all permissions have been set.
        suid-sgid-wrappers.hooks.rc_start = lib.mkForce ''
          rc_exec "${pkgs.runtimeShell} -e $daemon"
        '';
      }
      (lib.mkIf (config.nix.enable && !config.boot.isJail) {
        # rc.subr matches the command as an ERE, including any '+' in the store path.
        nix-daemon.shellVariables.pexp = lib.escapeRegex config.openbsd.rc.services.nix-daemon.daemon;
      })
      (lib.mkIf config.services.nginx.enable {
        # nginx changes the master's process title after startup.
        nginx.shellVariables.pexp = "nginx: master process ${lib.escapeRegex (lib.getExe' config.services.nginx.package "nginx")}( .*)?";
      })
      (lib.mkIf dhcp {
        # dhcpcd changes the manager's process title after startup.
        dhcpcd.shellVariables.pexp = "dhcpcd: \\[manager\\].*";
      })
      (lib.mkIf (networkPostStart != null) {
        # The upstream hook lets postStart hide an address-setup failure.
        network_interfaces.hooks.rc_start = lib.mkForce ''
          rc_exec "''${daemon} ''${daemon_flags}" || return $?
          (
            set -e
            ${networkPostStart}
          )
        '';
      })
    ];
    # NixBSD configures the addresses; apply the missing options afterward.
    init.services = lib.mkMerge [
      (lib.mkIf (config.console.keyMap != null) {
        console-keymap = {
          description = "Set the console keyboard layout";
          dependencies = [ "FILESYSTEMS" ];
          startType = "oneshot";
          startCommand = [
            (lib.getExe pkgs.openbsd.kbd)
            config.console.keyMap
          ];
        };
      })
      {
        network_interfaces.postStart =
          lib.mkIf (mtuInterfaces != [ ] || hasGateway || hasStaticIPv6)
            "${networkOptions}";
      }
      # OpenBSD has no FreeBSD -i flag. rc also loads this file before networking.
      (lib.mkIf (config.boot.kernel.sysctl != { }) (
        lib.genAttrs [ "sysctl" "sysctl-lastload" ] (_: {
          startCommand = lib.mkForce [
            (lib.getExe pkgs.openbsd.sysctl)
            "-f"
            "/etc/sysctl.conf"
          ];
        })
      ))
    ];
  };
}
