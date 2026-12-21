# A native package set seeded with the cross-built OpenBSD tools.
{
  nixpkgs,
  bootstrap,
  release ? (import ./release.nix).default,
  errata ? ((import ./release.nix).get release).errata,
  localSystem ? "x86_64-openbsd",
  config ? { },
  overlays ? [ ],
}:
let
  toolsFor =
    stage:
    stage.stdenv.openbsdBootstrap
    // {
      bashNonInteractive = stage.bashNative or stage.bashNonInteractive;
      coreutils = stage.coreutilsNative or stage.coreutils;
      perl = stage.perlNative or stage.perl;
      curl = stage.curlMinimal;
      inherit (stage)
        diffutils
        findutils
        gnugrep
        gnused
        gawk
        gnutar
        gzip
        bzip2
        file
        gnumake
        xz
        patch
        patchelf
        expand-response-params
        ;
    };
in
import nixpkgs {
  inherit localSystem;
  overlays = [
    (_: _: { openbsdRelease = release; })
    (import ./package-overrides.nix)
    (import ./errata.nix {
      registryFile = errata;
      select = name: name == "libcMinimal";
    })
  ]
  ++ overlays;
  # config.guess on OpenBSD otherwise needs arch from the base system.
  config = {
    configurePlatformsByDefault = true;
  }
  // config;
  stdenvStages =
    {
      lib,
      localSystem,
      config,
      overlays,
      ...
    }:
    let
      mkStdenv =
        tools:
        import ./native-stdenv.nix {
          inherit
            nixpkgs
            lib
            localSystem
            config
            ;
          bootstrap = tools;
        };

      # Keep setup hooks and fetchers on the previous stage's tools until their
      # dependencies can rebuild. Each stage only specifies what it replaces.
      mkStage = tools: attrs: {
        inherit config overlays;
        stdenv = (mkStdenv tools).override (
          attrs
          // {
            overrides =
              final: prev:
              {
                inherit (tools) bashNonInteractive coreutils perl;
                fetchurl = final.stdenv.fetchurlBoot;
              }
              // (attrs.overrides or (_: _: { })) final prev;
          }
        );
      };

      # Bootstrap Perl before libxcrypt, which itself needs Perl.
      bootstrapPerl =
        perl5:
        let
          perl = perl5.override {
            enableCrypt = false;
            self = perl;
          };
        in
        perl;

      rebuildShell = prev: {
        bashNative = prev.bashNonInteractive;
        coreutilsNative = prev.coreutils;
      };
    in
    [
      (
        _:
        mkStage bootstrap {
          overrides =
            final: prev:
            rebuildShell prev
            // {
              # Rebuild diff before XZ: xzdiff's tests compare anonymous pipes.
              diffutils = prev.diffutils.override { inherit (bootstrap) xz; };
              xz = prev.xz.overrideAttrs (old: {
                nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ final.diffutils ];
              });

              perl = bootstrapPerl prev.perl5;
            };
        }
      )
      (
        prevStage:
        mkStage (toolsFor prevStage) {
          name = "stdenv-openbsd-native-tools";
          overrides = final: prev: {
            compilerRtBootstrap = import ./native-compiler-rt.nix { pkgs = final; };
            compilerRtNative = import ./native-compiler-rt.nix {
              pkgs = final;
              libc = final.openbsd.libc;
            };
            rsync = prev.rsync.override {
              python3 = final.python3Minimal.overrideAttrs (old: {
                # Rsync's tests need ctypes. Use the previous stage to avoid a libc cycle.
                buildInputs = old.buildInputs ++ [ prevStage.libffi ];
                allowedReferences = old.allowedReferences ++ [ prevStage.libffi ];
              });
            };
            stdenvNoLibc = prev.stdenvNoLibc.override {
              cc = prev.stdenvNoLibc.cc.override (old: {
                # libc and libexecinfo both link against the compiler builtins.
                extraPackages = [ final.compilerRtBootstrap ];
                # The C libraries do not use unwinding. Inherited -lunwind
                # otherwise makes libpthread depend on the seed runtime.
                nixSupport = old.nixSupport // {
                  cc-cflags = map (flag: if flag == "--unwindlib=libunwind" then "--unwindlib=none" else flag) (
                    builtins.filter (flag: flag != "-lunwind") old.nixSupport.cc-cflags
                  );
                  cc-ldflags = builtins.filter (
                    flag: flag != "-L${lib.getLib bootstrap.libunwind}/lib"
                  ) old.nixSupport.cc-ldflags;
                };
              });
            };
            openbsd = prev.openbsd.overrideScope (
              _: old: {
                libc = old.libc.overrideAttrs (attrs: {
                  disallowedRequisites = (attrs.disallowedRequisites or [ ]) ++ [ bootstrap.libunwind ];
                });
                libcMinimal = old.libcMinimal.overrideAttrs (attrs: {
                  # Nixpkgs rewrites this private guard to "true", which is active in C23.
                  postInstall = (attrs.postInstall or "") + ''
                    substituteInPlace "$dev/include/sys/time.h" \
                      --replace-fail 'defined(_STANDALONE) || true' \
                        'defined(_STANDALONE) || defined (_LIBC)'
                  '';
                });
              }
            );
          };
        }
      )
      (
        prevStage:
        let
          tools = prevStage.stdenv.openbsdBootstrap;
          libraries = {
            libc = prevStage.openbsd.libc;
            compiler-rt = prevStage.compilerRtNative;
          };

          libraryStdenv = (mkStdenv (tools // libraries)).override {
            name = "stdenv-openbsd-native-libraries";
          };
          runtimes = import ./native-cxx-runtimes.nix {
            pkgs = prevStage;
            stdenv = libraryStdenv;
            inherit (libraries) compiler-rt;
          };
        in
        mkStage (tools // libraries // runtimes) {
          name = "stdenv-openbsd-native-runtimes";
          # Reuse Autotools from native-tools until the final package set rebuilds them.
          overrides = _: _: {
            inherit (prevStage) autoconf automake autoreconfHook;
          };
        }
      )
      (
        prevStage:
        let
          tools = prevStage.stdenv.openbsdBootstrap;
          python3 = import ./native-test-python.nix {
            pkgs = prevStage.stdenv.__bootPackages;
          };
          toolchain = import ./native-toolchain.nix {
            pkgs = prevStage;
            inherit python3;
          };
        in
        mkStage (tools // { inherit (toolchain) clang bintools; }) {
          name = "stdenv-openbsd-native-compiler";
          overrides =
            _: prev:
            rebuildShell prev
            // {
              inherit (prevStage) autoconf automake autoreconfHook;
              nativeToolchain = toolchain;
              nativeTestPython = python3;
            };
        }
      )
      (
        prevStage:
        let
          # Rebuild script interpreters first so the remaining tools' shebangs
          # and helper scripts no longer retain the earlier tools.
          tools = prevStage.stdenv.openbsdBootstrap // {
            bashNonInteractive = prevStage.bashNative;
            coreutils = prevStage.coreutilsNative;
          };
        in
        mkStage tools {
          name = "stdenv-openbsd-native-shell";
          overrides = _: prev: {
            inherit (prevStage) autoconf automake autoreconfHook;
            inherit (prevStage) nativeToolchain nativeTestPython;
            perlNative = bootstrapPerl prev.perl5;
          };
        }
      )
      (
        prevStage:
        let
          tools = toolsFor prevStage;
          # A library can occur in several stages with different inputs.
          compiler = prevStage.stdenv.__bootPackages;
          runtimes = compiler.stdenv.__bootPackages;
          libraries = runtimes.stdenv.__bootPackages;
          libcParts = with libraries.openbsd; [
            libcMinimal
            libm
            librthread
            librpcsvc
            libutil
            libexecinfo
            libkvm
            rtld
          ];
          builtWith =
            expected:
            lib.all (
              pkg:
              lib.assertMsg (
                pkg.stdenv.cc.cc.outPath == expected.clang.outPath
              ) "OpenBSD bootstrap: unexpected compiler for ${pkg.name}"
              && lib.assertMsg (
                pkg.stdenv.cc.bintools.bintools.outPath == expected.bintools.outPath
              ) "OpenBSD bootstrap: unexpected binutils for ${pkg.name}"
            );
          stage = mkStage tools {
            name = "stdenv-openbsd-native";
            # Forbid seed outputs without adding them as build inputs.
            disallowedRequisites = lib.unique (
              lib.concatMap (
                pkg:
                map builtins.unsafeDiscardStringContext (
                  builtins.filter (v: builtins.isString v && lib.hasPrefix "${builtins.storeDir}/" v) (
                    builtins.attrValues pkg
                  )
                )
              ) (builtins.attrValues bootstrap)
            );
            overrides = _: prev: {
              inherit (prevStage) nativeToolchain nativeTestPython;
              # These environments drop the compiler or replace its libc and linker.
              # Only the complete toolchain has the closure listed below.
              stdenvNoCC = prev.stdenvNoCC.override { allowedRequisites = null; };
              stdenvNoLibc = prev.stdenvNoLibc.override { allowedRequisites = null; };
            };
          };
          inherit (stage) stdenv;

          # Generic stdenv adds the compiler wrapper, patchelf and setup hooks.
          allowedRequisites =
            stdenv.initialPath
            ++ (with tools; [
              bzip2.out
              xz.out
              expand-response-params
              stdenv.cc.bintools
              bintools
              bintools.llvm
              bintools.llvm.lib
              bintools.lld
              clang
              clang.lib
              libc
              libc.dev
              libraries.openbsd.libcMinimal.dev
              libraries.openbsd.librpcsvc.dev
              compiler-rt
              compiler-rt.dev
              libunwind
              libunwind.dev
              libcxx
              libcxx.dev
            ])
            ++ libcParts
            ++ map lib.getLib [
              runtimes.libffi
              runtimes.libiconv
              runtimes.libxml2
              runtimes.zlib
              compiler.gmp
              prevStage.libiconv
              prevStage.zlib
              tools.gnugrep.pcre2
            ]
            ++ [ prevStage.ed ];
        in
        # libc and llvm-binutils are joins. Check the packages that compile their contents.
        assert builtWith bootstrap (
          libcParts
          ++ [ libraries.compilerRtBootstrap ]
          ++ (with tools; [
            compiler-rt
            libunwind
            libcxx
            clang
            bintools.llvm
            bintools.lld
          ])
        );
        assert builtWith tools (
          stdenv.initialPath
          ++ [
            tools.curl
            tools.perl
            tools.patchelf
            tools.expand-response-params
          ]
        );
        stage
        // {
          stdenv = stdenv.override {
            inherit allowedRequisites;
          };
        }
      )
    ];
}
