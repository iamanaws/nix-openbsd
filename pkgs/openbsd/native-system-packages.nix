{
  nativeNix,
  nixbsdSource,
  config ? { },
  errata,
  overlays ? [ ],
}:
let
  base = nativeNix.nativePackageSet;
in
import base.path {
  localSystem = "x86_64-openbsd";
  config = base.lib.recursiveUpdate base.config config;
  overlays =
    base.overlays
    ++ [
      (
        final: prev:
        let
          inherit (prev) lib;
          integration = prev.lib.composeExtensions (import (
            nixbsdSource + "/overlays/openbsd.nix"
          )) (import ../../overlays/nixbsd.nix) final prev;
          nativeGo =
            go:
            import ./native-go.nix {
              pkgs = final;
              inherit go;
            };
          # The esbuild JavaScript API requires a binary matching its lockfile version.
          esbuildFor =
            version: hash:
            final.buildPackages.esbuild.overrideAttrs (
              finalAttrs: _: {
                inherit version;
                src = final.fetchFromGitHub {
                  owner = "evanw";
                  repo = "esbuild";
                  tag = "v${finalAttrs.version}";
                  inherit hash;
                };
              }
            );
        in
        {
          haskell =
            let
              inherit (prev.haskell.lib.compose) addSetupDepend disableSharedLibraries overrideCabal;
              portsPatch =
                file: hash:
                final.fetchpatch {
                  name = "${file}.patch";
                  url = "https://raw.githubusercontent.com/openbsd/ports/20f5e9b9f03343a26f6023924b804b58f263c4c1/lang/ghc/patches/${file}";
                  extraPrefix = "";
                  inherit hash;
                };
              # Cabal must link internal libraries against their installed paths.
              enableCabalRPaths = dir: ''
                substituteInPlace ${dir}/src/Distribution/Simple/GHC/Build/Link.hs \
                  --replace-fail 'supportRPaths OpenBSD = False' 'supportRPaths OpenBSD = True'
              '';
              withCabalRPaths = overrideCabal (old: {
                postPatch = (old.postPatch or "") + enableCabalRPaths ".";
              });
              bootPkgs = prev.haskell.packages.ghc9103.override {
                ghc = final.callPackage ./ghc-bootstrap.nix { };
                buildHaskellPackages = bootPkgs;
                packageSetConfig = self: super: {
                  # Happy builds Cabal itself, so it must use the seed's unpatched Cabal.
                  happy-lib = disableSharedLibraries super.happy-lib;
                  Cabal_3_14_2_0 = withCabalRPaths super.Cabal_3_14_2_0;
                  vector = addSetupDepend self.Cabal_3_14_2_0 super.vector;
                };
              };
              # Nixpkgs' ghc912 alias currently selects a release candidate.
              ghc9124 = (prev.haskell.compiler.ghc9124.override { inherit bootPkgs; }).overrideAttrs (old: {
                patches = (old.patches or [ ]) ++ [
                  # Use getexecpath(3) so ghc-pkg finds its database when invoked by a relative path.
                  (portsPatch "patch-libraries_ghc-internal_src_GHC_Internal_System_Environment_ExecutablePath_hsc" "sha256-VyKhnn9fXJdtmxl7kXZCq12aBj8aVkY+tcOIv9pXVMg=")
                  (portsPatch "patch-libraries_ghc-boot_GHC_BaseDir_hs" "sha256-7iso6tw8lZlGjyS0wVo3bfbS9FL53E0OvmQ8DAmmNBk=")
                  ./ghc-openbsd-ibt.patch
                ];
                postPatch = old.postPatch + enableCabalRPaths "libraries/Cabal/Cabal";
                # ld -r merges objects. The linker wrapper adds -liconv, which requires a static archive.
                postInstall = old.postInstall + ''
                  ghc-settings-edit "$settingsFile" "Merge objects command" "${lib.getExe' final.stdenv.cc.bintools.bintools "ld"}"
                '';
              });
            in
            prev.haskell
            // {
              compiler = prev.haskell.compiler // {
                inherit ghc9124;
                ghc912 = ghc9124;
              };
              packages = prev.haskell.packages // {
                ghc912 = final.haskell.packages.ghc9124;
                ghc9124 = prev.haskell.packages.ghc9124.override {
                  packageSetConfig = _: super: {
                    network = overrideCabal (old: {
                      # OpenBSD recvmsg returns MSG_DONTWAIT (0x80) on nonblocking sockets.
                      postPatch = (old.postPatch or "") + ''
                        substituteInPlace tests/Network/Socket/ByteStringSpec.hs \
                          --replace-fail 'flags `shouldBe` mempty' 'flags `shouldBe` 0x80'
                      '';
                    }) super.network;
                    cabal-install = super.cabal-install.overrideScope (
                      cabalFinal: cabalPrev: {
                        Cabal_3_18_1_0 = withCabalRPaths cabalPrev.Cabal_3_18_1_0;
                        # Cabal 3.18 requires newer versions than GHC 9.12.4 bundles.
                        process = cabalFinal.process_1_6_30_0;
                        semaphore-compat = cabalFinal.semaphore-compat_2_0_1;
                        # Vector's test plugins link against GHC and need its bundled process.
                        inherit (super) vector;
                      }
                    );
                  };
                };
              };
            };
          rust_1_100 = final.callPackage ./native-rust.nix {
            rust = prev.rust_1_100;
            bootstrap = final.callPackage ./rust-bootstrap.nix { };
          };
          cargo-auditable = prev.cargo-auditable.override {
            # Both the bootstrap and final package test the bare-metal linker.
            callPackage =
              path: args: attrs:
              (prev.callPackage path args attrs).overrideAttrs (old: {
                postPatch = (old.postPatch or "") + ''
                  substituteInPlace cargo-auditable/src/target_json.rs \
                    --replace-fail thumbv7em-none-eabihf x86_64-unknown-none
                '';
              });
          };
          hdrhistogram_c = prev.hdrhistogram_c.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [ ./hdrhistogram-start-time.patch ];
          });
          # Our OpenBSD port and its V8 patches target Node 24.
          nodejs = final.nodejs_24;
          nodejs-slim = final.nodejs-slim_24;
          nodejs-slim_24 = final.callPackage ./nodejs { inherit (prev) nodejs-slim_24; };
          typescript_7 = prev.typescript_7.overrideAttrs (old: {
            nativeBuildInputs = old.nativeBuildInputs ++ [ final.buildPackages.makeBinaryWrapper ];
            postInstall = old.postInstall + ''
              # Go on OpenBSD needs the executable path in argv[0] to locate tsc's libraries without PATH.
              rm "$out/bin/tsc"
              makeBinaryWrapper "$out/lib/typescript/tsc" "$out/bin/tsc"
            '';
          });
          typescript_5 = prev.typescript_5.overrideAttrs (old: {
            # Nixpkgs disables dprint during the build. Only esbuild needs its install script.
            npmRebuildFlags = [ "esbuild" ];
            env = (old.env or { }) // {
              ESBUILD_BINARY_PATH = final.lib.getExe (
                esbuildFor "0.25.0" "sha256-L9jm94Epb22hYsU3hoq1lZXb5aFVD4FC4x2qNt0DljA="
              );
            };
          });
          blade-formatter = prev.blade-formatter.overrideAttrs (old: {
            env = (old.env or { }) // {
              ESBUILD_BINARY_PATH = final.lib.getExe (
                esbuildFor "0.25.8" "sha256-eouplmjMm8NRxW6kxrzaLtfKDQOMFSbYBq7bET7oQ5s="
              );
            };
          });
          sql-formatter = prev.sql-formatter.overrideAttrs (old: {
            preBuild = (old.preBuild or "") + ''
              substituteInPlace node_modules/.pnpm/path-extra@*/node_modules/path-extra/lib/path.js \
                --replace-fail "ost.indexOf('freebsd') === 0" "ost === 'openbsd' || ost.indexOf('freebsd') === 0"
            '';
          });
          moreutils = prev.moreutils.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [
              (final.fetchpatch {
                name = "moreutils-signal.patch";
                url = "https://raw.githubusercontent.com/openbsd/ports/cabd6b0dc72582413d52f1934d86500db9aff951/sysutils/moreutils/patches/patch-pee_c";
                extraPrefix = "";
                hash = "sha256-xLT2WtqpgxrvnfXNN5Zake83z2yWzz4iGqg8rdV++Ng=";
              })
            ];
          });
          gbenchmark = prev.lib.addMetaAttrs {
            platforms = prev.gbenchmark.meta.platforms ++ [ "x86_64-openbsd" ];
          } prev.gbenchmark;
          go_1_26 = nativeGo prev.go_1_26;
          go_1_27 = nativeGo prev.go_1_27;
          gdbm = prev.gdbm.overrideAttrs (old: {
            # OpenBSD's timer_settime is an ENOSYS stub. Use GDBM's setitimer fallback.
            configureFlags = old.configureFlags ++ [ "ac_cv_func_timer_settime=no" ];
          });
          php85 = (prev.php85.override { inherit (final) stdenv; }).overrideAttrs (old: {
            # OpenBSD ports also disable PCRE JIT under W^X.
            configureFlags = old.configureFlags ++ [ "--without-pcre-jit" ];
          });
          # YJIT needs a native Rust compiler.
          ruby_3_4 = (prev.ruby_3_4.override { yjitSupport = false; }).overrideAttrs (old: {
            # Ruby's configure can append a C standard flag to the compiler name.
            installCheckPhase =
              prev.lib.replaceString ''"$fallback_cc" != "$CC"'' ''"''${fallback_cc%% *}" != "$CC"''
                old.installCheckPhase;
          });
          lua5_4 = prev.lua5_4.override {
            self = final.lua5_4;
            packageOverrides = _: { luarocks_bootstrap, ... }: {
              luarocks_bootstrap = prev.lib.addMetaAttrs {
                platforms = luarocks_bootstrap.meta.platforms ++ prev.lib.platforms.openbsd;
              } luarocks_bootstrap;
            };
          };
          # Share the kernel toolchain with Zig, which needs every default LLVM target.
          llvmPackages_22 =
            (import ./native-toolchain.nix {
              pkgs = prev;
              python3 = base.nativeTestPython;
              llvmPackages = prev.llvmPackages_22;
              tools = prev;
              llvmTargets = "all";
            }).packages;
          zig_0_17 = (prev.zig_0_17.override { llvmPackages = final.llvmPackages_22; }).overrideAttrs (old: {
            patches = old.patches ++ [
              ./zig-native-libc.patch
              ./zig-openbsd-ibt.patch
              ./zig-openbsd-elf.patch
            ];
            # zig build --fetch compiles a native helper that locates libc through cc.
            passthru = old.passthru // {
              fetchDeps = old.passthru.fetchDeps.override { stdenvNoCC = final.buildPackages.stdenv; };
            };
            # Normalize llvm-config's versioned OpenBSD -l flags before Zig uses them.
            postPatch = old.postPatch + ''
              substituteInPlace CMakeLists.txt \
                --replace-fail 'find_package(llvm 22)' 'find_package(llvm 22)
              list(TRANSFORM LLVM_LIBRARIES REPLACE "^(-l.+)[.]so[.][0-9]+[.][0-9]+$" "\\1")'
              # Our LLD selects OpenBSD's versioned shared libraries with the _obsd emulation.
              substituteInPlace src/link/Lld.zig \
                --replace-fail 'try argv.append(ldm);' \
                'try argv.append(if (target.os.tag == .openbsd) try arena.print("{s}_obsd", .{ldm}) else ldm);'
            '';
            cmakeFlags = old.cmakeFlags ++ [
              (lib.cmakeFeature "ZIG_HOST_TARGET_TRIPLE" prev.stdenv.buildPlatform.system)
              # Zig asks the C++ compiler for libc++.so and libc++abi.so by filename.
              (lib.cmakeFeature "CMAKE_CXX_COMPILER_ARG1" "-B${lib.getLib prev.stdenv.cc.libcxx}/lib")
            ];
          });
          inherit (integration) libedit;
          dbus = prev.dbus.overrideAttrs (old: {
            # OpenBSD's sys/event.h needs the types from sys/types.h in the kqueue probe.
            postPatch = (old.postPatch or "") + ''
              substituteInPlace meson.build \
                --replace-fail '#include <sys/event.h>' '#include <sys/types.h>\n#include <sys/event.h>'
            '';
          });
          # Redis uses libc on OpenBSD. The system jemalloc dependency is unused.
          redis = (prev.redis.override { useSystemJemalloc = false; }).overrideAttrs (old: {
            # Link test modules through the compiler so they get the stack protector startup code.
            makeFlags = old.makeFlags ++ [ "LD=$(CC)" ];
          });
          postgresqlVersions = prev.postgresqlVersions // {
            postgresql_18 =
              (prev.postgresqlVersions.postgresql_18.override {
                llvmPackages = final.nativeToolchain.packages;
                # OpenBSD's uuid_create only generates version 4 UUIDs.
                libuuid = final.libossp_uuid;
              }).overrideAttrs
                (old: {
                  configureFlags = lib.remove "--with-uuid=e2fs" old.configureFlags ++ [
                    "--with-uuid=ossp"
                    # The OpenBSD configure fallback adds -lcurses even when readline links alone.
                    "pgac_cv_check_readline=-lreadline"
                  ];
                  # The linker wrapper misses the versioned libuuid.so when linking uuid-ossp.
                  makeFlags = (old.makeFlags or [ ]) ++ [ "UUID_LIBS=-Wl,-rpath,${final.libossp_uuid}/lib -luuid" ];
                  # Concurrent check-world groups fail to start their temporary clusters.
                  enableParallelChecking = false;
                });
          };
          postgresqlJitVersions = prev.postgresqlJitVersions // {
            postgresql_18_jit = final.postgresql_18.withJIT;
          };
          openssh = prev.openssh.overrideAttrs (old: {
            # Disabled regression tests still pull in libredirect, which needs sys/xattr.h.
            preCheck = if old.doCheck or false then old.preCheck else "";
          });
          openbsd = integration.openbsd.overrideScope (
            openbsdFinal: openbsdPrev: {
              mklocale = openbsdFinal.callPackage ./mklocale.nix { };
              localeData = openbsdFinal.callPackage ./locale-data.nix { };
              # Updating runtime Python must not invalidate the BSD source trees through rsync.
              mkDerivation = openbsdPrev.mkDerivation.override { inherit (base) rsync; };
              boot-config = openbsdPrev.boot-config.overrideAttrs (old: {
                # Only Linux needs the OpenBSD compatibility headers.
                buildInputs = [ ];
                meta = old.meta // {
                  platforms = prev.lib.platforms.openbsd;
                };
              });
              sys = openbsdPrev.sys.overrideAttrs (old: {
                patches = (old.patches or [ ]) ++ [ ./sys-pipe-eof.patch ];
                # The kernel needs OpenBSD's linker features, provided by our native LLD.
                preBuild = old.preBuild + ''
                  ln -sf ${lib.getExe' final.stdenv.cc.bintools.bintools "ld.lld"} "$TMP/bin/ld"
                '';
              });
            }
          );
          netbsd = prev.netbsd.overrideScope (
            _: netbsdPrev: {
              mkDerivation = netbsdPrev.mkDerivation.override { inherit (base) rsync; };
            }
          );
          nix = nativeNix;
          git =
            (prev.git.override {
              # Use Git's zlib backend, which includes OpenBSD's libz fixes.
              zlib-ng = final.zlib;
            }).overrideAttrs
              (old: {
                makeFlags = final.lib.remove "ZLIB_NG=1" old.makeFlags;
                # OpenBSD's regex implementation passes this upstream known-failure test.
                postPatch = (old.postPatch or "") + ''
                  substituteInPlace t/t7815-grep-binary.sh \
                    --replace-fail "test_expect_failure !CYGWIN,!MACOS 'git grep .fi a'" \
                      "test_expect_success !CYGWIN,!MACOS 'git grep .fi a'"
                '';
              });
          libressl = prev.libressl.overrideAttrs (old: {
            # CMake detects OpenBSD's target architecture with arch -s.
            nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ final.buildPackages.openbsd.arch ];
          });
          jq = prev.jq.overrideAttrs {
            # OpenBSD rejects TZ files outside /usr/share/zoneinfo; use equivalent rules.
            preInstallCheck = ''
              substituteInPlace tests/shtest \
                --replace-fail 'TZ=Asia/Tokyo' 'TZ=JST-9' \
                --replace-fail 'TZ=Europe/Paris' 'TZ=CET-1CEST,M3.5.0,M10.5.0/3' \
                --replace-fail 'TZ=Etc/GMT+7' 'TZ=GMT7'
            '';
          };
          tmux = prev.tmux.overrideAttrs (old: {
            postPatch = (old.postPatch or "") + ''
              # OpenBSD 8.0 removed imsg_get; detect it before using the system imsg API.
              substituteInPlace configure.ac \
                --replace-fail 'AC_SEARCH_LIBS(imsg_add, util,' 'AC_SEARCH_LIBS(imsg_get, util,'
            '';
          });
          python3 =
            (prev.python3Minimal.override {
              self = final.python3;
              withOpenssl = true;
              withSqlite = true;
              packageOverrides = import ./python-package-overrides.nix;
              __splices = prev.lib.genAttrs [
                "pythonOnBuildForBuild"
                "pythonOnBuildForHost"
                "pythonOnBuildForTarget"
                "pythonOnHostForHost"
                "pythonOnTargetForTarget"
              ] (_: final.python3);
            }).overrideAttrs
              (old: {
                # Keep compression and ctypes alongside the optional standard-library modules.
                buildInputs = old.buildInputs ++ [
                  final.zlib
                  final.libffi
                ];
                allowedReferences =
                  old.allowedReferences
                  ++ map prev.lib.getLib [
                    final.zlib
                    final.libffi
                    final.openssl
                    final.sqlite
                  ];
              });
          python3Packages = final.python3.pkgs;
          flock = (prev.flock.override { ronn = null; }).overrideAttrs (old: {
            # Skip man-page generation, which otherwise pulls Ruby into the bootstrap.
            makeFlags = (old.makeFlags or [ ]) ++ [ "man_MANS=" ];
          });
        }
      )
      (import ../../overlays/openbsd.nix)
      (import ./errata.nix {
        registryFile = errata;
        select = name: name != "libcMinimal";
      })
    ]
    ++ overlays;
  stdenvStages = { config, overlays, ... }: [
    (_: {
      inherit config overlays;
      inherit (base) stdenv;
    })
  ];
}
