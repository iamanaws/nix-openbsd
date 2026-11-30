{ nixbsd, project }:
{ lib, ... }:
let
  nixosModules = "${nixbsd.inputs.nixpkgs}/nixos/modules";
  daemon = "${nixbsd}/modules/services/system/nix-daemon.nix";
  installerTools = "${nixbsd}/modules/installer/tools/tools.nix";
  activation = "${nixbsd}/modules/system/activation/activation-script.nix";
in
{
  disabledModules = [
    "${nixosModules}/system/boot/loader/efi.nix"
    daemon
    installerTools
    activation
  ];
  imports = [
    (import ../security/doas.nix { nixpkgs = nixbsd.inputs.nixpkgs; })
    # Early root checks must use the configured device, including DUIDs.
    (
      {
        config,
        lib,
        pkgs,
        ...
      }@args:
      let
        original = import activation args;
        options = original.options.system;
        fsckFlags = lib.optionalString config.system.boot.autoFsck "-y";
        root = lib.escapeShellArg config.fileSystems."/".device;
        rewrite =
          script:
          if pkgs.stdenv.hostPlatform.isOpenBSD && config.fileSystems."/".device != "/dev/sd0a" then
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
                  mount -u -w ${root} /
                ''
              ]
              script
          else
            script;
      in
      original
      // {
        options = original.options // {
          system = options // {
            activationScripts = options.activationScripts // {
              apply =
                value:
                let
                  result = options.activationScripts.apply value;
                in
                result // { script = rewrite result.script; };
            };
            dryActivationScript = options.dryActivationScript // {
              default = rewrite options.dryActivationScript.default;
            };
          };
        };
      }
    )
    (
      {
        config,
        lib,
        pkgs,
        ...
      }@args:
      import installerTools (
        args
        // {
          pkgs = pkgs // {
            callPackages =
              file: overrides:
              let
                tools = pkgs.callPackages file overrides;
              in
              tools
              // {
                # The pinned version script is missing its revision substitution.
                nixos-version = tools.nixos-version.override {
                  replaceVarsWith =
                    args:
                    pkgs.replaceVarsWith (
                      args
                      // {
                        replacements = args.replacements // {
                          inherit (config.system) configurationRevision;
                        };
                      }
                    );
                };
              }
              // lib.optionalAttrs pkgs.stdenv.buildPlatform.isOpenBSD {
                nixos-rebuild = pkgs.callPackage ../../pkgs/openbsd/nixos-rebuild/package.nix {
                  inherit project;
                  nix = config.nix.package;
                };
              };
          };
        }
      )
    )
    # Keep the shared EFI options without NixOS's systemd random-seed service.
    (
      { config, lib, ... }@args:
      removeAttrs (import "${nixosModules}/system/boot/loader/efi.nix" args) [ "config" ]
    )
    # The shared Nix module now declares these options itself.
    (
      {
        config,
        lib,
        pkgs,
        ...
      }@args:
      let
        original = import daemon args;
      in
      original
      // {
        options = original.options // {
          nix = removeAttrs original.options.nix [
            "enable"
            "package"
            "nrBuildUsers"
          ];
        };
      }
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
  nixpkgs.overlays = lib.mkAfter [ (import ../../overlays/nixbsd.nix) ];
}
