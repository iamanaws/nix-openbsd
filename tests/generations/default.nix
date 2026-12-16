# Each service supplies the modules for A, B and its additional test cases.
{ flake, name }:
let
  native = flake.nixosConfigurations.openbsd-native;
  inherit (native) pkgs;
  spec = import ./${name}-fixtures.nix {
    inherit pkgs;
    inherit (pkgs) lib;
    inherit (native) config;
  };
  base = native.extendModules {
    modules = [
      { environment.systemPackages = [ pkgs.python3 ]; }
      (spec.common or { })
    ];
  };
  variants = {
    a = [ spec.a ];
    b = [ spec.b ];
    failed-activation = [
      spec.b
      { system.activationScripts."${name}Failure".text = "false"; }
    ];
  }
  // spec.variants;
  systems = pkgs.lib.mapAttrs (
    _: modules: (base.extendModules { inherit modules; }).config.system.build.toplevel
  ) variants;
in
pkgs.linkFarm "openbsd-${name}-generation-tests" (systems // (spec.tools or { }))
