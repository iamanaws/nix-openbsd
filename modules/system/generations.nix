{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.openbsd.system;
  services = config.openbsd.rc.services;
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
      boot = {
        console = config.boot.loader.stand-openbsd.console;
        fileSystems = lib.mapAttrs (_: fs: { inherit (fs) device fsType options; }) config.fileSystems;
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
      mkdir -p $out/bin
      ln -s ${metadata} $out/openbsd-system.json
      ln -s ${config.system.build.nixos-rebuild.switchToConfiguration} $out/bin/switch-to-configuration
    '';
    # A failed live activation must return to the manager, not open an interactive shell.
    system.activatableSystemBuilderCommands = lib.mkAfter ''
      substituteInPlace $out/activate \
        --replace-fail 'bash -i' 'if [[ ''${REALINIT:-0} == 1 ]]; then bash -i; fi'
    '';
  };
}
