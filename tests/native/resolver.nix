{
  lib,
  base,
  native ? false,
}:
let
  defaultRegistry = ../../pkgs/openbsd/errata/8.0.json;
  registry = builtins.fromJSON (builtins.readFile defaultRegistry);
  advisory = "common/015_libcasr";
  withoutAdvisory = builtins.toFile "unpatched-resolver.json" (
    builtins.toJSON (
      lib.updateManyAttrsByPath [
        {
          path = [
            "packages"
            "libcMinimal"
          ];
          update = entries: removeAttrs entries [ advisory ];
        }
      ] registry
    )
  );
  packagesFor =
    errata:
    (base.extendModules {
      modules = [
        { openbsd.errata = errata; }
      ]
      ++ lib.optional (!native) { nixpkgs.overlays = [ (import ../../overlays/openbsd.nix) ]; };
    }).pkgs;
  pkgs = packagesFor defaultRegistry;
  inherit (pkgs.stdenv.cc) libc;
  dynamic = [
    "mt"
    "dump"
    "ifconfig"
    "ipsecctl"
    "pfctl"
    "ping"
    "route"
    "umount"
  ];
  lookup = pkgs.runCommandCC "openbsd-resolver-probe" { } ''
    mkdir "$out"
    "$CC" ${./resolver.c} -o "$out/dynamic"
    "$CC" -static -Wl,-pie,-Map,static.map ${./resolver.c} -o "$out/static"
    grep -Fq '${libc}/lib/libc.a(asr_utils.o)' static.map
  '';
  checkStatic =
    pkg:
    pkg.overrideAttrs (old: {
      preBuild = (old.preBuild or "") + ''
        export NIX_LDFLAGS="$NIX_LDFLAGS -Map=$TMPDIR/static.map"
      '';
      postBuild = (old.postBuild or "") + ''
        grep -Fq '${libc}/lib/libc.a(' "$TMPDIR/static.map"
      '';
    });
in
assert registry.release == "8.0";
assert builtins.hasAttr advisory (registry.packages.libcMinimal or { });
assert libc.outPath != (packagesFor withoutAdvisory).stdenv.cc.libc.outPath;
pkgs.buildPackages.runCommand "openbsd-resolver-linkage"
  {
    nativeBuildInputs = [
      (if native then pkgs.nativeToolchain.llvm else pkgs.pkgsBuildBuild.llvmPackages.bintools-unwrapped)
    ];
  }
  ''
    set -o pipefail
    for exe in ${
      lib.escapeShellArgs (map (name: "${pkgs.openbsd.${name}}/bin/${name}") dynamic)
    } ${lookup}/dynamic; do
      llvm-readelf -lW "$exe" > interp
      grep -Fq '${libc}/libexec/ld.so]' interp
      llvm-readelf -dW "$exe" > dynamic
      grep -F 'RUNPATH' dynamic | grep -Fq '${libc}/lib'
      grep -F 'NEEDED' dynamic | grep -Fq '[libc.so.'
    done
    for exe in ${lib.getExe' (checkStatic pkgs.openbsd.kdump) "kdump"} ${lib.getExe' (checkStatic pkgs.openbsd.ktrace) "ktrace"} ${lookup}/static; do
      llvm-readelf -lW "$exe" > interp
      if grep -q INTERP interp; then exit 1; fi
    done
    ${lib.optionalString native ''
      ${lookup}/dynamic
      ${lookup}/static
    ''}
    touch "$out"
  ''
