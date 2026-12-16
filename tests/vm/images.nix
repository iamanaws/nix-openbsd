{
  flakeRef ? "path:" + toString ../..,
  flake ? builtins.getFlake flakeRef,
  system ? "x86_64-linux",
}:
let
  packages = flake.packages.${system};
  template = (import (flake.templates.native-system.path + "/flake.nix")).outputs {
    nix-openbsd = flake;
  };
  configuration = template.nixosConfigurations.my-openbsd;
  images = template.packages.${system};
  display = configuration.extendModules {
    modules = [ { boot.loader.stand-openbsd.console = lib.mkForce "pc0"; } ];
  };
  noGetty = display.extendModules {
    modules = [ { services.getty.enabled = false; } ];
  };
  diskId = "0123456789abcdef";
  duidSystem = configuration.extendModules {
    modules = [
      {
        fileSystems."/".device = lib.mkForce "${diskId}.a";
        fileSystems."/boot/efi".device = lib.mkForce "${diskId}.i";
      }
    ];
  };
  duidImages = flake.lib.mkNativeImages {
    configuration = duidSystem;
    inherit system;
  };
  noAutoFsck = duidSystem.extendModules {
    modules = [ { system.boot.autoFsck = false; } ];
  };
  wxSystem = configuration.extendModules {
    modules = [ { security.wxneeded.enable = true; } ];
  };
  splitBuilder = configuration.extendModules {
    modules = [
      {
        security.wxneeded.enable = true;
        nix.settings.build-dir = "/var/build/nix";
        fileSystems = {
          "/nix".device = "/dev/sd1a";
          "/var".device = "/dev/sd2a";
          "/var/build".device = "/dev/sd3a";
        };
      }
    ];
  };
  strictRoot = wxSystem.extendModules {
    modules = [ { fileSystems."/".options = lib.mkForce [ "nowxallowed" ]; } ];
  };
  wxMounts =
    system:
    builtins.filter (path: builtins.elem "wxallowed" system.config.fileSystems.${path}.options) (
      builtins.attrNames system.config.fileSystems
    );
  imagesFor =
    root: efi:
    flake.lib.mkNativeImages {
      inherit system;
      configuration = configuration.extendModules {
        modules = [
          {
            fileSystems."/".device = lib.mkForce root;
            fileSystems."/boot/efi".device = lib.mkForce efi;
          }
        ];
      };
    };
  rejects = root: efi: !(builtins.tryEval (imagesFor root efi).rawImage.name).success;
  rootArgument = lib.escapeShellArg "${diskId}.a";
  ttys = display.config.environment.etc.ttys.text;
  inherit (flake.inputs.nixbsd.inputs.nixpkgs) lib;
  enabled =
    name: text: builtins.match ".*\n${name}[ \t]+[^\n]*[ \t]on[ \t]+secure\n.*" ("\n" + text) != null;
in
# Keep local evaluation independent of the availability of a built guest system.
assert packages.default.meta.mainProgram == "run-openbsd-native-vm";
assert packages.native-system-image.guestInputs ? bootloader;
assert packages.native-system-image.guestInputs ? devices;
assert packages.native-system-image.guestInputs ? makedev;
assert configuration.config.networking.hostName == "my-openbsd";
assert configuration.pkgs.stdenv.buildPlatform.system == "x86_64-openbsd";
assert !configuration.config.services.httpd.enable;
assert !configuration.config.services.relayd.enable;
assert configuration.config.boot.loader.stand-openbsd.console == "com0";
assert display.config.boot.loader.stand-openbsd.console == "pc0";
assert lib.all (name: enabled name ttys) [
  "ttyC0"
  "ttyC1"
  "ttyC2"
  "ttyC3"
  "ttyC5"
];
assert !enabled "console" ttys;
assert !enabled "ttyC4" ttys;
assert !enabled "tty00" ttys;
assert enabled "tty00" configuration.config.environment.etc.ttys.text;
assert !enabled "ttyC0" configuration.config.environment.etc.ttys.text;
assert noGetty.config.environment.etc.ttys.text == "";
assert wxMounts configuration == [ ];
assert wxMounts wxSystem == [ "/" ];
assert
  wxMounts splitBuilder == [
    "/nix"
    "/var/build"
  ];
assert !(builtins.tryEval strictRoot.config.system.build.toplevel.drvPath).success;
assert builtins.elem "openbsd-wxneeded" splitBuilder.config.nix.settings.extra-system-features;
assert
  !(builtins.elem "openbsd-wxneeded" (
    configuration.config.nix.settings.extra-system-features or [ ]
  ));
assert lib.hasInfix "mount -u -w -o wxallowed /dev/sd0a /"
  wxSystem.config.system.activationScripts.script;
assert images.native-raw-image.format == "raw";
assert images.native-raw-image.filename == "disk.img";
assert images.native-system-image.filename == "openbsd-native.qcow2";
assert duidImages.rawImage.format == "raw";
assert configuration.config.system.build.images.raw-installer.name == "openbsd-raw-installer";
assert configuration.config.system.build.images.raw-installer.passthru.filePath == "install.img";
assert (imagesFor "${diskId}.a" "fedcba9876543210.i").rawInstaller.name == "openbsd-raw-installer";
assert !(builtins.tryEval (imagesFor "${diskId}.b" "${diskId}.i").rawInstaller.name).success;
assert !(builtins.tryEval (imagesFor "6e69786f62736469.a" "${diskId}.i").rawInstaller.name).success;
assert
  (imagesFor "${diskId}.a" "fedcba9876543210.i").installSet.name == "openbsd-native-install-set";
assert lib.hasInfix "fsck -y ${rootArgument}" duidSystem.config.system.activationScripts.script;
assert lib.hasInfix "mount -u -w ${rootArgument} /"
  duidSystem.config.system.activationScripts.script;
assert lib.hasInfix "mount -u -w ${rootArgument} /" duidSystem.config.system.dryActivationScript;
assert !(lib.hasInfix "/dev/sd0a" duidSystem.config.system.activationScripts.script);
assert lib.hasInfix "fsck  ${rootArgument}" noAutoFsck.config.system.activationScripts.script;
assert rejects "0000000000000000.a" "0000000000000000.i";
assert rejects "${diskId}.a" "fedcba9876543210.i";
assert rejects "${diskId}.b" "${diskId}.i";
assert rejects "/dev/sd1a" "/dev/sd1i";
assert rejects "${diskId}.a" "/dev/sd0i";
{
  passed = true;
  personalSystem =
    (configuration.extendModules { modules = [ ./test-user.nix ]; }).config.system.build.toplevel;
  image = images.native-system-image;
  rawImage = images.native-raw-image;
}
