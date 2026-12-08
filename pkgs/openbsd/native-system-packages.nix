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
          integration = prev.lib.composeExtensions (import (
            nixbsdSource + "/overlays/openbsd.nix"
          )) (import ../../overlays/nixbsd.nix) final prev;
          nativeGo =
            go:
            import ./native-go.nix {
              pkgs = final;
              inherit go;
            };
        in
        {
          rust_1_99 = final.callPackage ./native-rust.nix {
            rust = prev.rust_1_99;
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
          nodejs-slim_24 = final.callPackage ./nodejs { inherit (prev) nodejs-slim_24; };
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
          llvmPackages_22 =
            (import ./native-toolchain.nix {
              pkgs = prev;
              python3 = base.nativeTestPython;
              llvmPackages = prev.llvmPackages_22;
              # This package set has no bootstrap stages; use its native build tools.
              tools = prev;
            }).packages;
          # Keep the tested native libraries; reuse NixBSD's boot and login fixes.
          openssh = integration.openssh.overrideAttrs (old: {
            # Disabled regression tests still pull in libredirect, which needs sys/xattr.h.
            preCheck = if old.doCheck or false then old.preCheck else "";
          });
          openbsd = integration.openbsd.overrideScope (
            openbsdFinal: openbsdPrev: {
              mklocale = openbsdFinal.callPackage ./mklocale.nix { };
              localeData = openbsdFinal.callPackage ./locale-data.nix { };
              libcurses = openbsdPrev.libcurses.overrideAttrs (old: {
                # Debug header paths otherwise bring the compiler into the runtime closure.
                postInstall = (old.postInstall or "") + ''
                  find "$out/lib" -type f \( -name '*.a' -o -name '*.so.*' \) \
                    -exec "''${STRIP:-strip}" --strip-debug {} +
                '';
              });
              # Updating runtime Python must not invalidate the BSD source trees through rsync.
              mkDerivation = openbsdPrev.mkDerivation.override { rsync = base.rsync; };
              boot-config = (openbsdPrev.boot-config.override { compatHook = null; }).overrideAttrs (old: {
                # Native OpenBSD supplies the libc interfaces emulated by the Linux hook.
                meta = old.meta // {
                  platforms = prev.lib.platforms.openbsd;
                };
              });
              sys = openbsdPrev.sys.overrideAttrs (old: {
                # The kernel needs OpenBSD's linker features, provided by our native LLD.
                preBuild = old.preBuild + ''
                  ln -sf ${prev.lib.getExe' final.stdenv.cc.bintools.bintools "ld.lld"} "$TMP/bin/ld"
                '';
              });
            }
          );
          netbsd = prev.netbsd.overrideScope (
            _: netbsdPrev: {
              mkDerivation = netbsdPrev.mkDerivation.override { rsync = base.rsync; };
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
