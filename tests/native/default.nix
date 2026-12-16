{
  nixbsd,
  project,
  cores ? 8,
  memorySize ? 16384,
  scriptPkgs ? null,
}:
let
  host = nixbsd.inputs.nixpkgs.legacyPackages.x86_64-linux;
  # Generate fixtures natively when preparation runs inside OpenBSD.
  environmentPkgs = if scriptPkgs == null then host else scriptPkgs;
  guestScriptPkgs = if scriptPkgs == null then pkgs else scriptPkgs;
  seedMetadata = import ../../pkgs/openbsd/native-bootstrap.nix { inherit pkgs; };
  system = nixbsd.nixosConfigurations.openbsd-base.extendModules {
    modules = [
      ../../modules/system/openbsd.nix
      (import ../../modules/system/nixpkgs.nix {
        inherit nixbsd project;
        publishedBootstrap = seedMetadata;
        referenceUsers = true;
      })
      ({ lib, pkgs, ... }: {
        nixpkgs.buildPlatform = "x86_64-linux";
        # The BSD image builder creates a temporary partition but reads the store copy.
        # Disable the unused copy to avoid building the same 64 GiB partition twice.
        nixpkgs.overlays = [
          (_: prev: {
            callPackage =
              path: args:
              let
                result = prev.callPackage path (
                  if
                    builtins.isPath path
                    && toString path == "${nixbsd.outPath}/lib/make-disk-image.nix"
                    && (args.partitionTableType or null) == "bsd"
                  then
                    args
                    // {
                      # This builder reads the store partition; skip its unused temporary copy.
                      partitions = map (part: part // { tooLargeIntermediate = false; }) args.partitions;
                    }
                  else
                    args
                );
              in
              if
                builtins.isPath path
                && toString path == "${nixbsd.outPath}/lib/make-partition-image.nix"
                && (args.filesystem or null) == "ufs"
              then
                result.overrideAttrs (old: {
                  # Keep unused filesystem space sparse, as in the native VM image.
                  buildCommand = builtins.replaceStrings [ "/bin/makefs " ] [ "/bin/makefs -Z " ] old.buildCommand;
                })
              else
                result;
          })
        ];
        networking.hostName = lib.mkForce "native-packages";
        networking.useDHCP = true;
        services.openssh.enable = lib.mkForce false;
        # GENERIC only uses one CPU, even when QEMU exposes more.
        boot.kernel.package = lib.mkForce (pkgs.openbsd.sys.override { baseConfig = "GENERIC.MP"; });
        environment.systemPackages = [ guestLauncher ];
        # OpenBSD libc loads UTF-8 character data from this fixed path.
        system.activationScripts.openbsdLocales = ''
          mkdir -p /usr/share/locale
          ln -sfnT ${locales}/share/locale/UTF-8 /usr/share/locale/UTF-8
        '';
        nix.settings = {
          max-jobs = 1;
          inherit cores;
          fallback = true;
          substituters = lib.mkForce [
            "https://nix-openbsd.cachix.org"
            "https://cache.nixos.org"
          ];
          trusted-public-keys = [ "nix-openbsd.cachix.org-1:IbN25q8l3NyIq8L16AWaJ1MNTxZRiYdzO5eYFQv1J+4=" ];
        };
        virtualisation.vmVariant.virtualisation = {
          inherit cores memorySize;
          # Leave room for LLVM sources, native outputs and large-file tests.
          rootSize = "64g";
        };
      })
    ];
  };
  inherit (system) pkgs;
  locales = host.callPackage ../../pkgs/openbsd/locales.nix {
    inherit (pkgs.openbsd) source version;
  };
  recipe = import ../../pkgs/openbsd/libagentx.nix {
    inherit (pkgs) lib;
    mkDerivation = attrs: attrs;
  };
  source = (pkgs.openbsd.callPackage ../../pkgs/openbsd/libagentx.nix { }).src;
  # openbsd.makeMinimal uses buildPackages; this make must run in the guest.
  make = (pkgs.netbsd.makeMinimal.override { make-rules = pkgs.openbsd.make-rules; }).overrideAttrs {
    # Configure otherwise embeds the Linux sh found in the build environment.
    BSHELL = pkgs.runtimeShell;
  };
  environment = environmentPkgs.writeText "openbsd-native-environment.json" (
    builtins.toJSON {
      # Only self-builds use the running release's package set.
      nativeProject = if scriptPkgs == null then null else project;
      nixpkgs = nixbsd.inputs.nixpkgs.outPath;
      # Import sources with the recipes so guest builds can run without internet access.
      sources =
        map (p: p.src.outPath) (
          with host;
          [
            hello
            zlib
            pigz
            bashNonInteractive
            gnum4
            bison
            gnused
            gzip
            file
            coreutils
            diffutils
            findutils
            gnugrep
            pcre2
            gawk
            gnutar
            bzip2
            patch
            ed
            lzip
            patchelf
            gmp
            autoconf
            automake
            libtool
            texinfo
            gettext
            libiconvReal
            pkg-config-unwrapped
            gnumake
            xz
            perl
            python3Minimal
            libffi
            tcl
            expect
            dejagnu
            python3Packages.build
            python3Packages.calver
            python3Packages.editables
            python3Packages.flit-core
            python3Packages.hatchling
            python3Packages.iniconfig
            python3Packages.installer
            python3Packages.packaging
            python3Packages.pathspec
            python3Packages.pluggy
            python3Packages.psutil
            python3Packages.pygments
            python3Packages.pyproject-hooks
            python3Packages.pytest
            python3Packages.setuptools
            python3Packages.setuptools-scm
            python3Packages.tomli
            python3Packages.trove-classifiers
            python3Packages.vcs-versioning
            python3Packages.wheel
            curlMinimal
            openssl
            nghttp2
            libssh2
            libkrb5
            byacc
            c-aresMinimal
            libev
            libedit
            ncurses
            cmakeMinimal
            ninja
            re2c
            libuv
            libarchive
            libxml2
            expat
            zstd
            rsync
            rhash
            lz4
            lzo
            xxhash
            popt
            groff
            pax
            mandoc
            lndir
            which
          ]
        )
        ++ map (src: src.outPath) host.tzdata.srcs;
      # compiler-rt's src is filtered with a native runCommand, not a fetcher.
      llvmSource = (host.llvmPackages.callPackage ({ monorepoSrc }: monorepoSrc) { }).outPath;
      bsdSources = [
        host.netbsd.source.outPath
        pkgs.openbsd.source.outPath
      ];
      sourcePatches =
        host.bashNonInteractive.patches
        ++ host.libssh2.patches
        ++ host.libev.patches
        ++ host.lz4.patches
        ++ host.rsync.patches
        ++ host.expect.patches
        ++ host.openbsd.libcMinimal.patches
        ++ host.openbsd.make-rules.patches
        ++ host.openbsd.csu.patches
        # Includes the ENODATA fix also needed by OpenBSD's native Kerberos.
        ++ host.pkgsCross.x86_64-freebsd.krb5.patches;
      # Perl's postPatch replaces several bundled CPAN distributions.
      perlSources = host.perl.postPatch;
      # gnu-config embeds its two fetched scripts in unpackPhase rather than src.
      configScripts = host.gnu-config.unpackPhase;
      bootstrap = seedMetadata;
      make = make.outPath;
      bsdTools = map (p: p.outPath) [
        # OpenBSD provides fts; the NetBSD backport currently fails to compile.
        (pkgs.netbsd.install.override { fts = null; })
        pkgs.netbsd.tsort
        pkgs.openbsd.lorder
      ];
      inherit source;
      inherit (recipe) path preInstall;
    }
  );
  guestLauncher = pkgs.writeShellScriptBin "test-openbsd-native" ''
    exec /var/lib/native-test/bin/test-openbsd-native "$@"
  '';
  guestTest = guestScriptPkgs.writeShellScriptBin "test-openbsd-native" ''
    export NATIVE_NIXBSD=${nixbsd.outPath}
    export NATIVE_BUILD_CORES=${toString cores}
    export NATIVE_ENVIRONMENT=${environment}
    export NATIVE_PROJECT=${project}
    export NATIVE_RECIPE=$NATIVE_PROJECT/tests/native/package.nix
    export NATIVE_PACKAGES=$NATIVE_PROJECT/pkgs/openbsd/native-packages.nix
    export NATIVE_CONSUMER=$NATIVE_PROJECT/tests/native/consumer.c
    ${builtins.readFile ./test.sh}
  '';
  runner = host.lib.fileset.toSource {
    root = ../.;
    fileset = host.lib.fileset.unions [
      ./run.py
      ../guest.py
      ../prepare.py
    ];
  };
  vm = system.config.system.build.vm;
in
{
  inherit
    vm
    environment
    locales
    guestTest
    ;
  test = host.writeShellScriptBin "test-openbsd-native" ''
    export PATH=${host.nix}/bin:$PATH
    exec ${host.lib.getExe' host.python3 "python3"} ${runner}/native/run.py ${host.lib.getExe' vm "run-native-packages-vm"} ${guestTest} "$@"
  '';
}
