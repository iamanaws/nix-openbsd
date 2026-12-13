{
  lib,
  stdenv,
  fetchurl,
  patchelf,
  openbsd,
}:
let
  package =
    name: hash:
    fetchurl {
      url = "mirror://openbsd/8.0/packages/amd64/${name}.tgz";
      inherit hash;
    };
  libraries = [
    (package "gmp-6.3.0p0" "sha256-efwhDE3sNVOgkV+eYzpQgV36xNyFCIuIQQDXh0ucA0Q=")
    (package "libffi-3.8.0" "sha256-XHYHv2Tho554MmEK8A0H+kcPeSSUhSNupcW7WI9x/7w=")
    (package "libiconv-1.19" "sha256-/fRIx7O4gccUIwgC6Rtgn6uMZ922ATlvel5y6cJuZVE=")
  ];
in
stdenv.mkDerivation (finalAttrs: {
  pname = "ghc-openbsd-bootstrap";
  version = "9.10.3";
  src = package "ghc-${finalAttrs.version}p0" "sha256-jmaqfUu07OIiJWZnTRvUP4qeU0XRcwRWFCHM+cnz6ZE=";

  strictDeps = true;
  nativeBuildInputs = [ patchelf ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  dontPatchELF = true;
  installPhase = ''
    runHook preInstall

    mkdir -p "$out"
    tar -xzf "$src" -C "$out" bin lib
    for archive in ${lib.escapeShellArgs libraries}; do
      tar -xzf "$archive" -C "$out" lib include
    done
    # Nix's linker wrapper matches -lfoo against libfoo.so when adding RPATHs.
    for library in "$out"/lib/*.so.*; do
      ln -s "$(basename "$library")" "''${library%%.so.*}.so"
    done
    root="$out/lib/ghc-$version"
    chmod -R u+w "$root"
    for tool in "$root"/bin/*; do
      if [[ ! -L "$tool" ]]; then
        patchelf --set-interpreter ${stdenv.cc.libc}/libexec/ld.so \
          --set-rpath "$root/lib/x86_64-openbsd-ghc-$version-inplace:$out/lib:${stdenv.cc.libc}/lib:${openbsd.libcurses}/lib" "$tool"
      fi
    done

    # The ports wrappers and package database assume /usr/local.
    find "$out/bin" -type f -exec sed -i "s|/usr/local|$out|g" {} +
    patchShebangs "$out/bin"
    sed -i "s|/usr/local|$out|g" "$root"/lib/package.conf.d/*.conf
    substituteInPlace "$root/lib/settings" \
      --replace-fail '"clang"' "\"$CC\"" \
      --replace-fail '"clang++"' "\"$CXX\"" \
      --replace-fail /usr/bin/ld.lld "$LD"
    "$out/bin/ghc-pkg" --no-user-package-db recache

    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    cat > Main.hs <<'HS'
    import qualified Data.Map.Strict as Map
    import Distribution.Types.Version (mkVersion, versionNumbers)
    main = print (versionNumbers (Map.singleton "ghc" (mkVersion [9,10,3]) Map.! "ghc"))
    HS
    "$out/bin/ghc" -package containers -package Cabal-syntax Main.hs
    ./Main | grep -Fx '[9,10,3]'
    runHook postInstallCheck
  '';

  passthru = {
    targetPrefix = "";
    # GHC loads compiler plugins such as inspection-testing as shared libraries.
    enableShared = true;
    enableProfiledLibs = false;
    hasHaddock = false;
    llvmPackages = null;
    haskellCompilerName = "ghc-${finalAttrs.version}";
    hadrian = null;
  };

  meta = {
    description = "OpenBSD bootstrap compiler for native Haskell builds";
    license = lib.licenses.bsd3;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-openbsd" ];
    mainProgram = "ghc";
  };
})
