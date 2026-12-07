{
  lib,
  stdenv,
  fetchurl,
  patchelf,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "rust-openbsd-bootstrap";
  version = "1.98.1";

  src = fetchurl {
    url = "mirror://openbsd/8.0/packages/amd64/rust-bootstrap-${finalAttrs.version}.tgz";
    hash = "sha256-hVbabmGG3EW5/NyawyQlcG1V7kTo+8Mfm6NveYlryAw=";
  };

  strictDeps = true;
  nativeBuildInputs = [ patchelf ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    tar -xzf "$src" lib/rustc-bootstrap-amd64.tar
    tar -xf lib/rustc-bootstrap-amd64.tar --strip-components=1 -C "$out"
    for tool in cargo rustc rustdoc; do
      patchelf --set-interpreter ${stdenv.cc.libc}/libexec/ld.so "$out/bin/$tool"
    done
    for library in "$out"/lib/*.so.*; do
      chmod u+w "$library"
      patchelf --set-rpath "$out/lib" "$library"
    done
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    export PATH="$out/bin:$PATH" CARGO_HOME="$TMPDIR/cargo"
    cargo new --vcs none hello
    cargo run --offline --manifest-path hello/Cargo.toml | grep -Fx 'Hello, world!'
    runHook postInstallCheck
  '';

  passthru = {
    unwrapped = finalAttrs.finalPackage;
    targetPlatforms = [ "x86_64-openbsd" ];
    targetPlatformsWithHostTools = [ "x86_64-openbsd" ];
    badTargetPlatforms = [ ];
  };

  meta = {
    description = "OpenBSD bootstrap compiler for native Rust builds";
    license = with lib.licenses; [
      mit
      asl20
    ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = [ "x86_64-openbsd" ];
    mainProgram = "rustc";
  };
})
