{
  nixbsd,
  project,
  referenceUsers,
  publishedBootstrap,
}:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  releases = import ../../pkgs/openbsd/release.nix;
  moduleArgs = { inherit config lib pkgs; };
  nixosModules = "${nixbsd.inputs.nixpkgs}/nixos/modules";
  daemon = "${nixbsd}/modules/services/system/nix-daemon.nix";
  baseConfiguration = nixbsd.outPath + "/configurations/openbsd-base";
  installerTools = "${nixbsd}/modules/installer/tools/tools.nix";
  activation = "${nixbsd}/modules/system/activation/activation-script.nix";
in
{
  disabledModules = [
    "${nixosModules}/system/boot/loader/efi.nix"
    daemon
    installerTools
    baseConfiguration
    activation
  ];
  imports = [
    "${nixosModules}/programs/nushell.nix"
    (import ./package-lookup.nix { inherit nixbsd publishedBootstrap; })
    (
      let
        base = import baseConfiguration moduleArgs;
      in
      base
      // {
        documentation = lib.mkIf (!pkgs.stdenv.buildPlatform.isOpenBSD) base.documentation;
        # Only the reference systems use the example's accounts and root password.
        users = removeAttrs base.users ([ "defaultUserShell" ] ++ lib.optional (!referenceUsers) "users");
      }
    )
    (import ../security/doas.nix { nixpkgs = nixbsd.inputs.nixpkgs; })
    # Early root checks must use the configured device, including DUIDs.
    (
      let
        original = import activation moduleArgs;
        options = original.options.system;
        fsckFlags = lib.optionalString config.system.boot.autoFsck "-y";
        root = lib.escapeShellArg config.fileSystems."/".device;
        rootWx = lib.optionalString (builtins.elem "wxallowed"
          config.fileSystems."/".options
        ) " -o wxallowed";
        rewrite =
          script:
          if
            pkgs.stdenv.hostPlatform.isOpenBSD && (config.fileSystems."/".device != "/dev/sd0a" || rootWx != "")
          then
            lib.replaceStrings
              [
                ''
                  # TODO: Support other root paths
                  fsck ${fsckFlags} /dev/sd0a
                  mount -u -w /dev/sd0a /
                ''
              ]
              [
                ''
                  fsck ${fsckFlags} ${root}
                  mount -u -w${rootWx} ${root} /
                ''
              ]
              script
          else
            script;
      in
      lib.recursiveUpdate original {
        options.system = {
          activationScripts.apply =
            value:
            let
              result = options.activationScripts.apply value;
            in
            result // { script = rewrite result.script; };
          dryActivationScript.default = rewrite options.dryActivationScript.default;
        };
      }
    )
    (
      let
        # The pinned version script is missing its revision substitution.
        replaceVarsWith =
          args:
          pkgs.replaceVarsWith (
            lib.recursiveUpdate args {
              replacements.configurationRevision = config.system.configurationRevision;
            }
          );
        callPackages =
          file: overrides:
          let
            tools = pkgs.callPackages file overrides;
          in
          tools
          // {
            nixos-version = tools.nixos-version.override {
              inherit replaceVarsWith;
              nixosCodeName = config.system.nixos.codeName;
            };
            nixos-rebuild =
              if pkgs.stdenv.buildPlatform.isOpenBSD then
                pkgs.callPackage ../../pkgs/openbsd/nixos-rebuild/package.nix {
                  inherit project;
                  nix = config.nix.package;
                }
              else
                tools.nixos-rebuild;
          };
      in
      import installerTools {
        inherit config lib;
        pkgs = pkgs // {
          inherit callPackages;
        };
      }
    )
    # Keep the shared EFI options without NixOS's systemd random-seed service.
    (removeAttrs (import "${nixosModules}/system/boot/loader/efi.nix" moduleArgs) [ "config" ])
    # The shared Nix module now declares these options itself.
    (
      let
        original = import daemon moduleArgs;
      in
      lib.updateManyAttrsByPath [
        {
          path = [
            "options"
            "nix"
          ];
          update =
            options:
            removeAttrs options [
              "enable"
              "package"
              "nrBuildUsers"
            ];
        }
      ] original
    )
    (lib.mkAliasOptionModule
      [ "services" "displayManager" "hiddenUsers" ]
      [ "services" "xserver" "displayManager" "hiddenUsers" ]
    )
    # The portal module refers to FUSE even when disabled.
    (lib.mkRemovedOptionModule [
      "programs"
      "fuse"
      "enable"
    ] "FUSE integration is not supported on OpenBSD.")
  ];
  options.openbsd.release = lib.mkOption {
    type = lib.types.enum releases.names;
    default = releases.default;
    description = "OpenBSD source release or pinned development snapshot.";
  };
  options.openbsd.errata = lib.mkOption {
    type = lib.types.nullOr lib.types.path;
    default = (releases.get config.openbsd.release).errata;
    description = "OpenBSD source errata registry for the managed system.";
  };
  config.users.groups.wscons = lib.mkIf (config.openbsd.release == "current") { gid = 32765; };
  config.nixpkgs.overlays = lib.mkAfter [
    (_: _: { openbsdRelease = config.openbsd.release; })
    (import ../../overlays/nixbsd.nix)
    (import ../../pkgs/openbsd/errata.nix { registryFile = config.openbsd.errata; })
  ];
}
