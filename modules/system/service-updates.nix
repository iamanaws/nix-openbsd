{ lib, ... }: {
  config._module.args.checkConfig = import ../services/check-config.nix { inherit lib; };

  options.openbsd.system.services = lib.mkOption {
    default = { };
    description = "Configuration files, validation commands and reload behavior for rc services.";
    type = lib.types.attrsOf (
      lib.types.submodule (
        { name, ... }: {
          options = {
            files = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [
                "${name}.conf"
                name
              ];
              description = "Paths below /etc whose changes require updating the service.";
            };
            check = lib.mkOption {
              type = lib.types.lines;
              default = "";
              description = "Shell code that checks the candidate configuration. $target is the new system store path. A nonzero exit status fails activation.";
            };
            reload = lib.mkOption {
              type = lib.types.bool;
              default = false;
              description = "Reload through rc.d when only configuration files change.";
            };
          };
        }
      )
    );
  };
}
