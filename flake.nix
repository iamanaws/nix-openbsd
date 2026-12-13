{
  description = "OpenBSD packages, NixBSD modules and a work-in-progress native stdenv";

  nixConfig = {
    extra-substituters = [ "https://nix-openbsd.cachix.org" ];
    extra-trusted-public-keys = [
      "nix-openbsd.cachix.org-1:IbN25q8l3NyIq8L16AWaJ1MNTxZRiYdzO5eYFQv1J+4="
    ];
  };

  inputs = {
    builderBase.url = "github:iamanaws/nix-openbsd/openbsd-8.0";
    nixbsd.url = "github:iamanaws/nixbsd/openbsd";
  };

  outputs =
    {
      self,
      nixbsd,
      builderBase,
      ...
    }:
    let
      # Keep seed producers fixed so VM hosts share the same native guest closure.
      system = "x86_64-linux";
      inherit (nixbsd.inputs.nixpkgs) lib;
      hostSystems = [
        system
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forAllHosts = lib.genAttrs hostSystems;

      releases = import ./pkgs/openbsd/release.nix;
      stable = {
        release = releases.default;
        errata = (releases.get releases.default).errata;
      };
      packageSources = {
        nixpkgs = nixbsd.inputs.nixpkgs.outPath;
        nixbsdSource = nixbsd.outPath;
      };
      crossPackagesFor =
        settings:
        if settings == stable then
          openbsdBase.pkgs
        else
          import ./pkgs/openbsd/cross-packages.nix (packageSources // settings);
      bootstrapFor =
        settings: import ./pkgs/openbsd/native-bootstrap.nix { pkgs = crossPackagesFor settings; };
      publishedBootstrap = import (builderBase + "/pkgs/openbsd/native-bootstrap.nix") {
        pkgs = builderBase.nixosConfigurations.openbsd-base.pkgs;
      };
      mkNativePackages =
        settings:
        import ./pkgs/openbsd/package-set.nix {
          inherit (packageSources) nixpkgs nixbsdSource;
          inherit publishedBootstrap;
          inherit (settings) release errata;
          seedMetadata = bootstrapFor settings;
        } { };
      nativeSystemPackages = mkNativePackages stable;
      nativeNix = nativeSystemPackages.nix;
      nixpkgsModule =
        {
          referenceUsers ? false,
        }:
        import ./modules/system/nixpkgs.nix {
          inherit nixbsd referenceUsers publishedBootstrap;
          # Keep documentation and test changes out of installed nixos-rebuild.
          project = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [
              ./compat.nix
              ./default.nix
              ./flake.lock
              ./flake.nix
              ./installer
              ./modules
              ./overlays
              ./pkgs
              ./vm
              ./www
            ];
          };
        };
      switchModule = nixbsd.outPath + "/modules/system/activation/switchable-system.nix";
      nativeModule = { config, pkgs, ... }: {
        system.build.images.raw-installer =
          (mkNativeImages { configuration = { inherit config pkgs; }; }).rawInstaller;
        # Keep the base system settings and let native profiles choose their documentation.
        disabledModules = [ switchModule ];
        imports = [
          # Keep the NixBSD option and install the OpenBSD activation program.
          (
            {
              config,
              lib,
              pkgs,
              ...
            }:
            {
              inherit (import switchModule { inherit config lib pkgs; }) options;
            }
          )
          ./modules/system/generations.nix
          ./modules/system/locale.nix
        ];
        documentation = {
          man.cache.enable = lib.mkDefault config.documentation.man.mandoc.enable;
          man.man-db.enable = lib.mkDefault false;
          man.mandoc.enable = lib.mkDefault (
            config.documentation.enable
            && config.documentation.man.enable
            && !config.documentation.man.man-db.enable
          );
          doc.enable = lib.mkDefault false;
          info.enable = lib.mkDefault false;
          nixos.enable = lib.mkDefault false;
        };
        nix.package = lib.mkDefault pkgs.nix;
        security.doas.enable = lib.mkDefault true;
        services.smtpd.enable = lib.mkDefault true;
        nixpkgs.pkgs =
          if config.openbsd.release == stable.release && config.openbsd.errata == stable.errata then
            nativeSystemPackages
          else
            mkNativePackages { inherit (config.openbsd) release errata; };
        nixpkgs.overlays = lib.mkForce [ ];
        nixpkgs.buildPlatform = lib.mkForce "x86_64-openbsd";
        boot.kernel.package = lib.mkForce (pkgs.openbsd.sys.override { baseConfig = "GENERIC.MP"; });
        nix.settings = {
          cores = 0; # Use the CPUs available inside the guest.
          max-jobs = 1;
        };
      };
      openbsdNative = openbsdWebserver.extendModules {
        modules = [ nativeModule ];
      };

      hostPackages = forAllHosts (
        hostSystem:
        if hostSystem == system then
          openbsdWebserver.config.virtualisation.vmVariant.virtualisation.host.pkgs
        else if hostSystem == "aarch64-linux" then
          import nixbsd.inputs.nixpkgs {
            system = hostSystem;
            config = { };
            inherit (openbsdBase.pkgs) overlays;
          }
        else
          nixbsd.inputs.nixpkgs.legacyPackages.${hostSystem}
      );
      imageArgs = imageSystem: {
        cross = openbsdWebserver.pkgs;
        hostPkgs = hostPackages.${imageSystem};
        pkgs =
          if imageSystem == system then openbsdWebserver.pkgs.buildPackages else hostPackages.${imageSystem};
        nixbsdSource = nixbsd.outPath;
      };
      mkNativeImages =
        {
          configuration,
          system ? "x86_64-linux",
          rootSize ? "4g",
        }:
        let
          # macOS uses its matching Linux builder for image assembly.
          imageSystem = if system == "aarch64-darwin" then "aarch64-linux" else system;
          settings = { inherit (configuration.config.openbsd) release errata; };
          rootDevice = configuration.config.fileSystems."/".device;
          efiDevice = configuration.config.fileSystems."/boot/efi".device;
          duid = builtins.match "([0-9a-f]{16})[.]a" rootDevice;
          diskId = if duid == null then null else builtins.head duid;
          images = imagesFor false;
          imagesFor =
            buildNativeSystem:
            import ./vm/native.nix (
              imageArgs imageSystem
              // {
                cross = if settings == stable then openbsdWebserver.pkgs else crossPackagesFor settings;
                inherit buildNativeSystem;
                nativeSystem = configuration.config.system.build.toplevel;
                console = configuration.config.boot.loader.stand-openbsd.console;
                inherit rootSize diskId;
              }
            );
          diskImages =
            assert lib.assertMsg (
              (rootDevice == "/dev/sd0a" && efiDevice == "/dev/sd0i")
              || (diskId != null && diskId != "0000000000000000" && efiDevice == "${diskId}.i")
            ) "Native images require /dev/sd0a and /dev/sd0i, or matching nonzero DUID.a and DUID.i devices.";
            images;
        in
        assert lib.assertMsg (lib.elem system hostSystems) "Unsupported native image host: ${system}";
        assert lib.assertMsg (
          configuration.pkgs.stdenv.hostPlatform.system == "x86_64-openbsd"
          && configuration.pkgs.stdenv.buildPlatform.system == "x86_64-openbsd"
        ) "Native images require a native amd64 OpenBSD configuration.";
        {
          inherit (diskImages) image rawImage;
          inherit (images) installSet;
          rawInstaller =
            assert lib.assertMsg (
              builtins.attrNames configuration.config.fileSystems == [
                "/"
                "/boot/efi"
              ]
              && configuration.config.fileSystems."/".fsType == "ffs"
              && configuration.config.fileSystems."/boot/efi".fsType == "msdos"
              && configuration.config.swapDevices == [ ]
            ) "The installer supports an FFS root and EFI partition.";
            import ./installer/image.nix {
              pkgs = hostPackages.${imageSystem};
              release = releases.get settings.release;
              inherit rootDevice efiDevice;
              inherit (configuration.config.boot.loader.stand-openbsd) console;
              installSet = (imagesFor true).installSet;
            };
        };
      nativeImages = lib.genAttrs [ system "aarch64-linux" ] (
        imageSystem:
        mkNativeImages {
          system = imageSystem;
          configuration = openbsdNative;
        }
      );
      nativeVMs = forAllHosts (
        hostSystem:
        let
          # macOS uses its matching Linux builder for image assembly.
          imageSystem = if hostSystem == "aarch64-darwin" then "aarch64-linux" else hostSystem;
          inherit (nativeImages.${imageSystem}) image rawImage;
          # Firmware executes in the amd64 guest, regardless of the launcher's host.
          firmwarePath = builtins.unsafeDiscardStringContext openbsdWebserver.pkgs.buildPackages.OVMF.fd.outPath;
          firmware = builtins.appendContext firmwarePath { "${firmwarePath}".path = true; };
        in
        {
          inherit image rawImage;
          builder = import ./vm/launcher.nix {
            pkgs = hostPackages.${hostSystem};
            inherit firmware;
            builder = true;
            image =
              (import ./vm/native.nix (
                imageArgs imageSystem
                // {
                  nativeSystem = builderBase.packages.${system}.native-system;
                }
              )).image;
          };
          launcher = import ./vm/launcher.nix {
            pkgs = hostPackages.${hostSystem};
            inherit image firmware;
          };
        }
      );
      nativeVM = nativeVMs.${system};
      nativeNixTarballs = forAllHosts (
        hostSystem:
        import ./pkgs/openbsd/binary-tarball.nix {
          pkgs = hostPackages.${hostSystem};
          nix = nativeNix;
          cacert = nativeSystemPackages.cacert;
        }
      );

      openbsdBase = nixbsd.nixosConfigurations.openbsd-base.extendModules {
        modules = [
          ./modules/system/openbsd.nix
          (nixpkgsModule { referenceUsers = true; })
          ({ pkgs, ... }: {
            nixpkgs.buildPlatform = system;
            system.switch.enable = lib.mkDefault pkgs.stdenv.buildPlatform.isOpenBSD;
          })
        ];
      };

      openbsdWebserver = openbsdBase.extendModules {
        modules = [
          ./modules/profiles/common.nix
          ({ lib, pkgs, ... }: {
            nix.package = if pkgs.stdenv.buildPlatform.isOpenBSD then pkgs.nix else nativeNix;
            networking.hostName = lib.mkForce "openbsd-webserver";
            system.stateVersion = "25.05";

            services.cron.enable = true;

            services.newsyslog = {
              enable = true;
              config = ''
                /var/cron/log		root:wheel	600  3     10   *     Z
                /var/log/authlog	root:wheel	640  7     *    168   Z
                /var/log/daemon			640  5     300  *     Z
                /var/log/messages			644  5     300  *     Z
                /var/log/maillog	root:wheel	640  7     *    24    Z
                /var/log/secure			600  7     *    168   Z
              '';
            };

            services.syslogd = {
              enable = true;
              config = ''
                *.notice;auth,authpriv,cron,ftp,kern,lpr,mail,user.none	/var/log/messages
                kern.debug;syslog,user.info				/var/log/messages
                auth.info						/var/log/authlog
                authpriv.debug					/var/log/secure
                cron.info						/var/cron/log
                daemon.info						/var/log/daemon
                mail.info						/var/log/maillog
              '';
            };

            services.sensorsd.enable = true;

            services.snmpd = {
              enable = true;
              config = ''
                # Localhost-only SNMPv2c demonstration.
                listen on 127.0.0.1 snmpv2c
                read-only community public
                system contact "nixbsd-demo"
                system location "qemu"
              '';
            };

            services.ntpd = {
              enable = true;
              config = ''
                servers pool.ntp.org
              '';
            };

            services.resolvd = {
              enable = true;
            };

            services.pf = {
              enable = true;
              config = ''
                set skip on lo
                block return
                pass
              '';
            };

            services.httpd = {
              enable = true;
              documentRoot = ./www;
              config = ''
                server "default" {
                  listen on 127.0.0.1 port 8080
                  root "/htdocs"
                  log style combined
                }
              '';
            };

            services.relayd = {
              enable = true;
              config = ''
                table <webserver> { 127.0.0.1 }

                http protocol "http" {
                  match request header append "X-Forwarded-For" value "$REMOTE_ADDR"
                }

                relay "www" {
                  listen on 0.0.0.0 port 80
                  protocol "http"
                  forward to <webserver> port 8080 check http "/" code 200
                }
              '';
            };

            virtualisation.vmVariant = {
              virtualisation = {
                graphics = false;
                memorySize = 1024;
                forwardPorts = [
                  {
                    from = "host";
                    host = {
                      address = "127.0.0.1";
                      port = 8080;
                    };
                    guest.port = 80;
                  }
                  {
                    from = "host";
                    host = {
                      address = "127.0.0.1";
                      port = 2222;
                    };
                    guest.port = 22;
                  }
                ];
              };
            };
          })
        ];
      };
    in
    {
      formatter = lib.genAttrs lib.systems.flakeExposed (
        system: nixbsd.inputs.nixpkgs.legacyPackages.${system}.nixfmt-tree
      );

      lib.mkNativeSystem =
        {
          modules,
          specialArgs ? { },
        }:
        # Import the base module without inheriting the named base's hostname.
        nixbsd.lib.nixbsdSystem {
          inherit specialArgs;
          modules = [
            ./modules/system/openbsd.nix
            (nixpkgsModule { })
            ./modules/profiles/common.nix
            nativeModule
            { system.stateVersion = "25.05"; }
          ]
          ++ modules;
        };
      lib.mkNativeImages = mkNativeImages;
      nixosModules.services = ./modules/services;
      nixosModules.minimal = ./modules/profiles/minimal.nix;
      templates.native-system = {
        path = ./templates/native-system;
        description = "A native OpenBSD configuration with raw and QCOW2 image exports";
      };

      nixosConfigurations.openbsd-base = openbsdBase;
      nixosConfigurations.openbsd-webserver = openbsdWebserver;
      nixosConfigurations.openbsd-native = openbsdNative;
      nixosConfigurations.openbsd-current = openbsdNative.extendModules {
        modules = [ { openbsd.release = "current"; } ];
      };

      legacyPackages.x86_64-openbsd = nativeSystemPackages;
      devShells.x86_64-openbsd.default = nativeSystemPackages.mkShell {
        name = "openbsd-development";
      };

      apps = forAllHosts (
        hostSystem:
        let
          pkgs = hostPackages.${hostSystem};
        in
        {
          nixos-rebuild = {
            type = "app";
            program = lib.getExe (
              pkgs.callPackage ./pkgs/openbsd/nixos-rebuild/package.nix {
                project = self.outPath;
              }
            );
          };
          with-builder = {
            type = "app";
            program = "${
              import ./vm/with-builder.nix {
                inherit pkgs;
                project = self.outPath;
              }
            }/bin/with-builder";
          };
          build-image = {
            type = "app";
            program = "${
              import ./installer/command.nix {
                inherit pkgs;
                project = self.outPath;
              }
            }/bin/build-image";
          };
          test = {
            type = "app";
            program = "${
              import ./tests {
                inherit pkgs;
                source = self.outPath;
              }
            }/bin/test-openbsd";
          };
          native-vm = {
            type = "app";
            program = "${nativeVMs.${hostSystem}.launcher}/bin/run-openbsd-native-vm";
          };
          test-native-vm = {
            type = "app";
            program = "${
              import ./tests/vm/default.nix {
                inherit pkgs;
                source = self.outPath;
              }
            }/bin/test-openbsd-native-vm";
          };
        }
        // lib.optionalAttrs (hostSystem == system) {
          prepare-release = {
            type = "app";
            program = lib.getExe (
              pkgs.writeShellApplication {
                name = "prepare-release";
                runtimeInputs = with pkgs; [
                  cachix
                  coreutils
                  diffutils
                  gnugrep
                  jq
                  nix
                  python3
                  socat
                ];
                runtimeEnv.project = self.outPath;
                text = builtins.readFile ./tools/prepare-release.sh;
              }
            );
          };
        }
        // lib.optionalAttrs (lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.signify) {
          update-errata = {
            type = "app";
            program = lib.getExe (pkgs.callPackage ./tools/errata { });
          };
        }
      );

      checks =
        forAllHosts (
          hostSystem:
          {
            local = import ./tests/local.nix {
              pkgs = hostPackages.${hostSystem};
              source = self.outPath;
            };
          }
          // lib.optionalAttrs (hostSystem == system) {
            resolver = import ./tests/native/resolver.nix {
              inherit lib;
              base = openbsdBase;
            };
          }
        )
        // {
          x86_64-openbsd = (import ./tests/packages { inherit (nativeSystemPackages) callPackage; }) // {
            resolver = import ./tests/native/resolver.nix {
              inherit lib;
              base = openbsdNative;
              native = true;
            };
            go = (import ./tests/go { pkgs = nativeSystemPackages; }).all;
          };
        };

      packages =
        forAllHosts (hostSystem: {
          builder-vm = nativeVMs.${hostSystem}.builder;
          native-vm = nativeVMs.${hostSystem}.launcher;
          native-system-image = nativeVMs.${hostSystem}.image;
          native-raw-image = nativeVMs.${hostSystem}.rawImage;
          native-nix = nativeNix;
          native-nix-binary-tarball = nativeNixTarballs.${hostSystem};
          native-system = openbsdNative.config.system.build.toplevel;
        })
        // {
          x86_64-openbsd = {
            update-errata = nativeSystemPackages.callPackage ./tools/errata {
              inherit (nativeSystemPackages.openbsd) signify;
            };
            native-nix = nativeNix;
            native-system = openbsdNative.config.system.build.toplevel;
            inherit (nativeSystemPackages)
              doas
              hello
              jq
              curl
              sqlite
              sqlite-utils
              tmux
              libevent
              fmt
              go
              shfmt
              python3
              ;
            git = nativeSystemPackages.gitMinimal;
            inherit (nativeSystemPackages.openbsd) slaacd slaacctl;
            smtpd = nativeSystemPackages.openbsd.smtpd;
            python-cffi = nativeSystemPackages.python3.withPackages (ps: [
              ps.cffi
              ps.setuptools
            ]);
          };

          ${system} = {
            inherit (hostPackages.${system}.callPackage ./vm/stock-7.9.nix { })
              openbsd79-install-iso
              openbsd79-kernel
              ;
            builder-vm = nativeVM.builder;
            native-vm = nativeVM.launcher;
            native-system-image = nativeVM.image;
            native-raw-image = nativeVM.rawImage;
            native-nix = nativeNix;
            native-nix-binary-tarball = nativeNixTarballs.${system};
            native-system = openbsdNative.config.system.build.toplevel;
            inherit (openbsdWebserver.pkgs.openbsd)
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
            default = openbsdWebserver.config.system.build.vm;
            minimal-vm = openbsdBase.config.system.build.vm;
            vm = openbsdWebserver.config.system.build.vm;
            system-image = openbsdWebserver.config.system.build.systemImage;
            toplevel = openbsdWebserver.config.system.build.toplevel;
          };
        };
    };
}
