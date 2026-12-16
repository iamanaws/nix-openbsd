{
  flake,
  withCronctl ? true,
}:
let
  base = flake.nixosConfigurations.openbsd-native.extendModules {
    modules = [ cron ];
  };
  inherit (base) pkgs;
  system = modules: (base.extendModules { inherit modules; }).config.system.build.toplevel;
  job =
    name:
    pkgs.writeShellScript "cron-job-${name}" ''
      set -eu
      umask 077
      test "$(id -un)" = daemon
      ${pkgs.lib.getExe pkgs.sqlite} /var/lib/cron-test/jobs.db \
        "create table if not exists runs (generation text, uid integer); insert into runs values ('${name}', $(id -u));"
    '';
  cron = { lib, pkgs, ... }: {
    environment.systemPackages = [ pkgs.sqlite ];
    services.cron = {
      enable = true;
      controlPackage = lib.mkIf (!withCronctl) null;
      systemCronJobs = lib.mkBefore [
        ''MAILTO=""''
        "@reboot daemon ${pkgs.lib.getExe' pkgs.coreutils "echo"} boot >> /var/lib/cron-test/boots"
      ];
    };
    services.tempfiles.directories = {
      "/var/lib/cron-test" = {
        mode = "0700";
        user = "daemon";
        group = "daemon";
      };
      "/var/lib/directory-test" = {
        mode = "0700";
        user = "daemon";
        group = "daemon";
      };
    };
    # Fail one reload so recovery can reload the previous configuration.
    openbsd.rc.services.cron.hooks.rc_reload = lib.mkIf withCronctl (
      lib.mkBefore ''
        if [ -f /run/cron-fail-reload ]; then
          rm /run/cron-fail-reload
          return 1
        fi
      ''
    );
  };
  changed = { lib, pkgs, ... }: {
    networking.hostName = lib.mkOverride 40 "generation-b";
    networking.interfaces.lo0.ipv4.addresses = [
      {
        address = "192.0.2.22";
        prefixLength = 32;
      }
    ];
    boot.kernel.sysctl."net.inet.ip.forwarding" = 1;
    environment.etc."generation-test".text = "generation B\n";
    nix.settings.connect-timeout = 17;
    environment.systemPackages = [ pkgs.hello ];
    services = {
      sensorsd.config = lib.mkAfter "\n# generation B";
      openssh.settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
      };
      ntpd.config = lib.mkForce "server 127.0.0.3\n";
      tempfiles.directories = {
        "/var/lib/directory-test" = {
          mode = lib.mkForce "0750";
          user = lib.mkForce "root";
          group = lib.mkForce "wheel";
        };
        "/var/lib/directory-test/new" = { };
      };
      httpd.documentRoot = lib.mkForce (pkgs.writeTextDir "index.html" "NixBSD generation B\n");
    };
    init.services.generation_probe = {
      description = "Generation test daemon";
      dependencies = [ "DAEMON" ];
      startType = "foreground";
      startCommand = [
        (pkgs.lib.getExe' pkgs.coreutils "sleep")
        "12345"
      ];
    };
  };
  generationB = [
    changed
    { services.cron.systemCronJobs = [ "* * * * * daemon ${job "b"}" ]; }
  ];
  generations = {
    a = system [
      ({ lib, ... }: {
        services.cron.systemCronJobs = [ "* * * * * daemon ${job "a"}" ];
        services.ntpd.config = lib.mkForce "server 127.0.0.2\n";
      })
    ];
    b = system generationB;
    pending-kernel = system (
      generationB
      ++ [
        ({ lib, ... }: {
          environment.etc."generation_probe/settings".text = "updated";
          # A distinct bootable kernel path without rebuilding the kernel.
          system.systemBuilderCommands = lib.mkAfter ''
            cp -L "$out/kernel" "$out/test-kernel"
            mv -T "$out/test-kernel" "$out/kernel"
          '';
        })
      ]
    );
    routing = system [ ./routing.nix ];
    no-pf = system [ ({ lib, ... }: { services.pf.enable = lib.mkForce false; }) ];
    failed-pf-start = system [ { init.services.pf.postStart = "false"; } ];
    dhcpcd = system [ { networking.dhcpcd.enable = true; } ];
    flows = system [
      ./routing.nix
      ({ lib, ... }: {
        services.ipsec.config = lib.mkForce ''
          flow esp out from 198.18.42.1 to 198.18.42.2 type deny
          flow esp out from 198.18.42.1 to 198.18.42.4 type deny
        '';
      })
    ];
    ikev1 = system [
      ({ lib, ... }: {
        services.isakmpd = {
          enable = true;
          config = "";
        };
        services.openssh.hostKeys = lib.mkForce [
          {
            type = "ed25519";
            path = "/etc/ssh/generation_host_key";
          }
        ];
      })
    ];
    invalid-ntpd = system [
      ({ lib, ... }: {
        services.ntpd.config = lib.mkForce "this is not an ntpd configuration";
      })
    ];
    invalid-sshd = system [
      ({ lib, pkgs, ... }: {
        environment.etc."ssh/sshd_config".source = lib.mkForce (
          pkgs.writeText "invalid-sshd_config" "InvalidSSHSetting yes\n"
        );
      })
    ];
    invalid = system [
      ({ lib, ... }: {
        services.httpd.config = lib.mkForce "this is not an httpd configuration";
        services.ntpd.config = lib.mkForce "server 127.0.0.2\n";
      })
    ];
    failed-ntpd-start = system [
      changed
      ({ lib, ... }: {
        init.services.ntpd.preStart = lib.mkAfter "false";
      })
    ];
    failed-start = system [
      changed
      ({ lib, ... }: {
        init.services.httpd.preStart = lib.mkAfter "false";
      })
    ];
    failed-activation = system [
      changed
      {
        system.activationScripts.generationFailure.text = "false";
      }
    ];
    failed-directories = system [
      changed
      { services.tempfiles.directories."/var/lib/directory-test/blocker/child" = { }; }
    ];
    invalid-cron = system [
      ({ lib, ... }: {
        services.cron.systemCronJobs = [ "60 * * * * daemon true" ];
        services.ntpd.config = lib.mkForce "server 127.0.0.2\n";
      })
    ];
  };
  systems =
    if withCronctl then
      generations
    else
      pkgs.lib.genAttrs [ "a" "b" ] (
        name: system [ { services.cron.systemCronJobs = [ "* * * * * daemon ${job name}" ]; } ]
      );
in
systems
// {
  all = pkgs.linkFarm "openbsd-generation-test-systems" systems;
}
