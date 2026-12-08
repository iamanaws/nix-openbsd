{ config, lib, ... }:
let
  cfg = config.security.wxneeded;
  mountPoints = map (fs: fs.mountPoint) (builtins.attrValues config.fileSystems);
  containingMount =
    path:
    lib.foldl' (
      parent: mount:
      if
        (path == mount || lib.hasPrefix (mount + "/") path)
        && builtins.stringLength mount > builtins.stringLength parent
      then
        mount
      else
        parent
    ) "/" mountPoints;
  buildDir = config.nix.settings.build-dir;
  selected = map containingMount [
    builtins.storeDir
    buildDir
  ];
in
{
  options.security.wxneeded.enable = lib.mkEnableOption ''
    writable, executable memory for any user running a WXNEEDED program
    from the filesystems containing the Nix store or build directory.
    This includes the root filesystem when those paths reside there
  '';

  options.fileSystems = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule (
        { config, ... }: {
          config.options = lib.mkIf (cfg.enable && builtins.elem config.mountPoint selected) [ "wxallowed" ];
        }
      )
    );
  };

  config = lib.mkIf cfg.enable {
    nix.settings.build-dir = lib.mkDefault "/nix/var/nix/builds";
    nix.settings.extra-system-features = [ "openbsd-wxneeded" ];
    assertions =
      map
        (fs: {
          assertion =
            builtins.elem "wxallowed" fs.options
            && lib.intersectLists [ "nowxallowed" "noexec" ] fs.options == [ ];
          message = "security.wxneeded requires an executable mount with wxallowed at ${fs.mountPoint}.";
        })
        (
          builtins.filter (fs: builtins.elem fs.mountPoint selected) (builtins.attrValues config.fileSystems)
        );
  };
}
