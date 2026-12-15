{
  flakeRef ? toString ../.,
  cross ? true,
  bootstrap ? true,
}:
let
  flake = builtins.getFlake flakeRef;
  native = flake.legacyPackages.x86_64-openbsd;
  inherit (native) lib;
  outputs =
    prefix: packages:
    lib.concatMapAttrs (
      name: package:
      lib.listToAttrs (
        map (
          output: lib.nameValuePair "${prefix}${name}.${output}" package.${output}.outPath
        ) package.outputs
      )
    ) packages;
  seeds = import (flake.outPath + "/pkgs/openbsd/native-bootstrap.nix") {
    pkgs = flake.nixosConfigurations.openbsd-base.pkgs;
  };
in
{
  roots =
    outputs "" flake.packages.x86_64-openbsd
    // outputs "openbsd." {
      inherit (native.openbsd)
        hexdump
        kbd
        ksh
        nologin
        vi
        whereis
        ;
    }
    // {
      # Keep the inputs used to assemble these environments, including their
      # bootstrap-stage tools, even when the finished outputs omit them.
      "build.perl-env" = (native.perl.withPackages (_: [ ])).inputDerivation.outPath;
      "build.libc" = native.stdenv.cc.libc.inputDerivation.outPath;
      "build.openssh.dev" = native.openssh.dev.outPath;
      "build.installShellFiles" = native.installShellFiles.outPath;
    }
    // outputs "image." (flake.packages.x86_64-linux.native-system-image.guestInputs or { })
    // lib.optionalAttrs cross (
      outputs "cross." {
        # Keep cache policy independent of new Linux flake outputs.
        inherit (flake.packages.x86_64-linux)
          openbsd79-install-iso
          openbsd79-kernel
          acme-client
          arp
          bgpctl
          bgpd
          cron
          crontab
          dhcpd
          dhcpleased
          dhcpleasectl
          doas
          httpd
          ikectl
          iked
          ipsecctl
          isakmpd
          libagentx
          libedit
          libkeynote
          libpcap
          libradius
          netstat
          newsyslog
          ntpctl
          ntpd
          ospfctl
          ospfd
          pfctl
          pflogd
          ping
          rad
          relayctl
          relayd
          resolvd
          ripctl
          ripd
          sensorsd
          slaacd
          slaacctl
          smtpd
          snmp
          snmp_mibs
          snmpd
          snmpd_metrics
          syslogc
          syslogd
          tcpdump
          traceroute
          unwind
          w
          ;
      }
    );
  bootstrap = lib.optionalAttrs bootstrap (
    lib.concatMapAttrs (
      name: seed:
      lib.mapAttrs' (output: path: lib.nameValuePair "${name}.${output}" path) (
        lib.filterAttrs (_: value: builtins.isString value && lib.hasPrefix "/nix/store/" value) seed
      )
    ) seeds
  );
}
