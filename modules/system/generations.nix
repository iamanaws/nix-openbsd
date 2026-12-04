{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.openbsd.system;
  services = config.openbsd.rc.services;
  network = config.networking;
  interfaces = builtins.attrValues network.interfaces;
  addresses =
    family: key:
    lib.concatMap (
      i:
      map (a: [
        i.name
        family
        a.address
        (toString a.prefixLength)
      ]) i.${key}.addresses
    ) interfaces;
  gateway =
    family: g:
    lib.optional (g != null && g.address != "") (
      [
        family
        "default"
        g.address
      ]
      ++ lib.optionals (g.interface != null) [
        "-ifp"
        g.interface
      ]
      ++ lib.optionals (g.metric != null) [
        "-priority"
        (toString g.metric)
      ]
    );
  autoconf = daemon: option: ip: {
    enabled = builtins.hasAttr daemon services;
    all = network.${option};
    include = map (i: i.name) (lib.filter (i: i.${option} == true) interfaces);
    exclude = map (i: i.name) (
      lib.filter (i: i.${option} == false || (i.${option} == null && i.${ip}.addresses != [ ])) interfaces
    );
  };
  rcSettings =
    name:
    lib.filterAttrs (
      k: _:
      builtins.elem k (
        map (s: "${name}_${s}") [
          "user"
          "timeout"
          "rtable"
          "execdir"
          "logger"
        ]
      )
    ) config.openbsd.rc.conf;
  oneshots = map (service: lib.replaceStrings [ "-" ] [ "_" ] service.name) (
    lib.filter (service: service.startType == "oneshot") (builtins.attrValues config.init.services)
  );
  release = (import ../../pkgs/openbsd/release.nix).get config.openbsd.release;
  metadata = pkgs.writeText "openbsd-system.json" (
    builtins.toJSON {
      version = 1;
      etc = lib.mapAttrs' (_: entry: lib.nameValuePair entry.target (toString entry.source)) (
        lib.filterAttrs (_: entry: entry.enable) config.environment.etc
      );
      services = lib.mapAttrs' (
        _: service:
        lib.nameValuePair service.name (
          {
            script = toString config.environment.etc."rc.d/${service.name}".source;
            flags = config.openbsd.rc.conf."${service.name}_flags" or "";
            inherit (cfg.services.${service.name}) files check;
          }
          // lib.optionalAttrs (rcSettings service.name != { }) { rc = rcSettings service.name; }
          // lib.optionalAttrs (lib.elem service.name oneshots) { oneshot = true; }
          // lib.optionalAttrs cfg.services.${service.name}.reload { reload = true; }
        )
      ) services;
      network = {
        addresses = addresses "inet" "ipv4" ++ addresses "inet6" "ipv6";
        gateways = gateway "-inet" network.defaultGateway ++ gateway "-inet6" network.defaultGateway6;
        mtu = lib.listToAttrs (
          map (i: lib.nameValuePair i.name i.mtu) (lib.filter (i: i.mtu != null) interfaces)
        );
        inet = autoconf "dhcpleased" "useDHCP" "ipv4";
        inet6 = autoconf "slaacd" "useSLAAC" "ipv6";
      };
      ipsecCommand = lib.optionals config.services.ipsec.enable (
        [ (lib.getExe' config.services.ipsec.package "ipsecctl") ] ++ config.services.ipsec.extraFlags
      );
      boot = {
        console = config.boot.loader.stand-openbsd.console;
        fileSystems = lib.listToAttrs (
          map (
            fs:
            lib.nameValuePair fs.mountPoint (
              { inherit (fs) device fsType options; } // lib.optionalAttrs (!fs.writable) { writable = false; }
            )
          ) config.system.build.fileSystems
        );
        rc = builtins.removeAttrs config.openbsd.rc.conf (
          lib.concatMap (s: [ "${s.name}_flags" ] ++ builtins.attrNames (rcSettings s.name)) (
            builtins.attrValues services
          )
        );
      };
    }
  );
in
{
  imports = [ ./nixbsd-service-updates.nix ];
  config = {
    openbsd.system.services = lib.mapAttrs' (_: svc: lib.nameValuePair svc.name { }) services;
    system.systemBuilderCommands = ''
      echo ${lib.escapeShellArg release.id} > $out/openbsd-version
      mkdir -p $out/bin
      ln -s ${metadata} $out/openbsd-system.json
    ''
    + lib.optionalString config.system.switch.enable ''
      ln -s ${config.system.build.nixos-rebuild.switchToConfiguration} $out/bin/switch-to-configuration
    '';
    # A failed live activation must return to the manager, not open an interactive shell.
    system.activatableSystemBuilderCommands = lib.mkAfter ''
      substituteInPlace $out/activate \
        --replace-fail 'bash -i' 'if [[ ''${REALINIT:-0} == 1 ]]; then bash -i; fi'
    '';
  };
}
