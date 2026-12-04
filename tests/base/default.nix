# Run with: nix eval --impure --json --file tests/base/default.nix passed
{
  flakeRef ? "path:" + toString ../..,
}:
let
  flake = builtins.getFlake flakeRef;
  inherit (flake.inputs.nixbsd.inputs.nixpkgs) lib;
  base = flake.nixosConfigurations.openbsd-base;
  native = flake.lib.mkNativeSystem { modules = [ ]; };
  withoutKsh = native.extendModules { modules = [ { programs.ksh.enable = false; } ]; };
  minimal = native.extendModules { modules = [ flake.nixosModules.minimal ]; };
  minimalWithPing = minimal.extendModules {
    modules = [ ({ pkgs, ... }: { environment.defaultPackages = [ pkgs.openbsd.ping ]; }) ];
  };
  hasTool =
    system: name:
    builtins.elem (toString system.pkgs.openbsd.${name}) (
      map toString system.config.environment.systemPackages
    );
  diagnostics = [
    "netstat"
    "ping"
    "route"
    "traceroute"
  ];
  network = base.extendModules {
    modules = [
      {
        imports = [
          (flake.outPath + "/modules/services/syslogd.nix")
          (flake.outPath + "/modules/services/pflogd.nix")
          (flake.outPath + "/modules/services/isakmpd.nix")
        ];
        nixpkgs.overlays = [ (import ../../overlays/openbsd.nix) ];
        services.syslogd = {
          enable = true;
          config = "*.notice /var/log/messages";
        };
        services.pflogd.enable = true;
        services.isakmpd = {
          enable = true;
          config = "";
        };
        networking.interfaces.vio0 = {
          mtu = 1400;
          ipv6.addresses = [
            {
              address = "2001:db8::2";
              prefixLength = 64;
            }
          ];
        };
        networking.defaultGateway6 = {
          address = "2001:db8::1";
          interface = "vio0";
          metric = 10;
        };
      }
    ];
  };
  script =
    (builtins.head network.config.init.services.network_interfaces.startCommand).text
    + "\n"
    + network.config.system.build.openbsdNetworkOptions.text;
  extra = base.extendModules {
    modules = [
      {
        # MTU must also apply to interfaces without static addresses.
        networking.interfaces.vio1.mtu = 1450;
        networking.defaultGateway = "192.0.2.1";
      }
    ];
  };
  extraScript =
    (builtins.head extra.config.init.services.network_interfaces.startCommand).text
    + "\n"
    + extra.config.system.build.openbsdNetworkOptions.text;
  noDHCP = base.extendModules { modules = [ { networking.useDHCP = false; } ]; };
  disabledDhcpleased = base.extendModules {
    modules = [ { networking.dhcpleased.enable = false; } ];
  };
  legacy = base.extendModules { modules = [ { networking.dhcpcd.enable = true; } ]; };
  interfaceDHCP = noDHCP.extendModules {
    modules = [ { networking.interfaces.vio0.useDHCP = true; } ];
  };
  imageOnly = native.extendModules { modules = [ { system.switch.enable = false; } ]; };
  liveServices =
    (flake.nixosConfigurations.openbsd-native.extendModules {
      modules = [
        {
          openbsd.system.services.sshd.reload = false;
          openbsd.system.services.example.reload = true;
        }
      ];
    }).config.openbsd.system.services;
in
assert base.config.users.users.bestie.isNormalUser;
assert builtins.elem "wheel" base.config.users.users.bestie.extraGroups;
assert
  base.config.users.users.root.initialHashedPassword
  == base.config.users.users.bestie.initialHashedPassword;
assert !(native.config.users.users ? bestie);
assert native.config.users.users.root.initialHashedPassword == "!";
assert native.config.users.defaultUserShell == native.config.programs.ksh.package;
assert native.config.programs.ksh.package != native.pkgs.openbsd.ksh;
assert withoutKsh.config.users.defaultUserShell == withoutKsh.pkgs.bashInteractive;
assert native.config.environment.etc ? "ksh.kshrc";
assert withoutKsh.config.environment.etc ? "ksh.kshrc";
assert native.config.environment.etc ? kshrc;
assert !(withoutKsh.config.environment.etc ? kshrc);
assert
  liveServices.example.files == [
    "example.conf"
    "example"
  ];
assert !liveServices.sshd.reload;
assert builtins.elem "ssh/sshd_config" liveServices.sshd.files;
assert lib.hasInfix "/bin/sshd" liveServices.sshd.check;
assert hasTool base "rcctl";
assert hasTool native "rcctl" && lib.all (hasTool native) diagnostics;
assert hasTool minimal "rcctl" && !lib.any (hasTool minimal) diagnostics;
assert hasTool minimalWithPing "ping" && !(hasTool minimalWithPing "traceroute");
assert lib.versions.major base.pkgs.openbsd.sys.stdenv.cc.version == "22";
assert lib.versions.major base.pkgs.stdenv.cc.version == "21";
assert lib.versions.major flake.legacyPackages.x86_64-openbsd.openbsd.sys.stdenv.cc.version == "22";
assert lib.versions.major flake.legacyPackages.x86_64-openbsd.stdenv.cc.version == "21";
assert base.config.openbsd.rc.conf.pf == false;
assert base.config.system.switch.enable == false;
assert base.config.virtualisation.vmVariant.fileSystems."/".noCheck;
assert native.config.system.switch.enable;
assert lib.hasInfix "$out/bin/switch-to-configuration" native.config.system.systemBuilderCommands;
assert
  !lib.hasInfix "$out/bin/switch-to-configuration" imageOnly.config.system.systemBuilderCommands;
assert base.config.openbsd.rc.services ? dhcpleased;
assert !(base.config.openbsd.rc.services ? dhcpcd);
assert legacy.config.openbsd.rc.services.dhcpcd.shellVariables.pexp == "dhcpcd: \\[manager\\].*";
assert !(noDHCP.config.openbsd.rc.services ? dhcpcd);
assert !(noDHCP.config.openbsd.rc.services ? dhcpleased);
assert !(disabledDhcpleased.config.openbsd.rc.services ? dhcpleased);
assert interfaceDHCP.config.openbsd.rc.services ? dhcpleased;
assert lib.hasInfix "ifconfig vio0 mtu 1400" script;
assert lib.hasInfix "ifconfig vio1 mtu 1450" extraScript;
assert lib.hasInfix "inet6 2001:db8::2/64 alias" script;
assert lib.hasInfix "add -inet default 192.0.2.1" extraScript;
assert lib.hasInfix "add -inet6 default 2001:db8::1 -ifp vio0 -priority 10" script;
assert lib.hasInfix "change -inet6 default 2001:db8::1 -ifp vio0 -priority 10" script;
{
  passed = true;
  # Check boot configuration, then exercise the service's repeat-start path.
  probe = ''
    if bash -eu <<'OPENBSD_NETWORK_PROBE'
      check_network() {
        ${lib.getExe' network.pkgs.openbsd.ifconfig "ifconfig"} vio0 | grep 'mtu 1400'
        ${lib.getExe' network.pkgs.openbsd.ifconfig "ifconfig"} vio0 | grep 'inet6 2001:db8::2 '
        ${lib.getExe' network.pkgs.openbsd.route "route"} -n get -inet6 default | grep 'gateway: 2001:db8::1'
      }
      check_network
      /etc/rc.d/network_interfaces start
      check_network
      ${lib.getExe' network.pkgs.openbsd.ifconfig "ifconfig"} pflog0 create 2>/dev/null ||
        ${lib.getExe' network.pkgs.openbsd.ifconfig "ifconfig"} pflog0
      ${lib.getExe' network.pkgs.openbsd.ifconfig "ifconfig"} pflog0 up
      ${lib.concatMapStringsSep "\n"
        (name: ''
          service=/etc/rc.d/${name}
          pattern=${lib.escapeShellArg network.config.openbsd.rc.services.${name}.shellVariables.pexp}
          "$service" stop
          # This base test keeps PF disabled, which also disables pflogd in rc.conf.
          "$service" -f start
          "$service" check
          ${lib.getExe' network.pkgs.openbsd.pkill "pgrep"} -xf "$pattern"
          "$service" stop
          if "$service" check || ${lib.getExe' network.pkgs.openbsd.pkill "pgrep"} -xf "$pattern"; then
            echo '${name} survived stop' >&2
            exit 1
          fi
          "$service" -f start
          "$service" check
        '')
        [
          "syslogd"
          "pflogd"
          "isakmpd"
        ]
      }
      work=$(mktemp -d)
      trap 'rm -rf "$work"' EXIT
      # Run the generated hook in its own shell, as rc.subr requires.
      sed '/^rc_cmd /d' /etc/rc.d/network_interfaces > "$work/network_hook"
      cat >> "$work/network_hook" <<'CHECK_NETWORK_FAILURE'
    rc_exec() { return 29; }
    status=0
    rc_start || status=$?
    test "$status" -eq 29
    CHECK_NETWORK_FAILURE
      chmod +x "$work/network_hook"
      "$work/network_hook"
    OPENBSD_NETWORK_PROBE
    then
      printf '\nOPENBSD_NETWORK_%s\n' PASS
    else
      printf '\nOPENBSD_NETWORK_%s\n' FAIL
    fi
  '';
  vm = network.config.system.build.vm;
}
