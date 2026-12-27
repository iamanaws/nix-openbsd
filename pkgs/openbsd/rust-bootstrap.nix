{
  lib,
  stdenv,
  fetchurl,
  patchelf,
  xz,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "rust-openbsd-bootstrap";
  version = "1.100.0";

  src = fetchurl {
    # OpenBSD 8.0 packages Rust 1.98.1. Use the newer amd64 seed from ports/lang/rust.
    url = "mirror://openbsd/distfiles/rust/rustc-bootstrap-amd64-${finalAttrs.version}.tar.lz";
    hash = "sha256-oOm+kVqfVVgvW6I/DVMfjt8jffgqd3Cnewpyv8AEb78=";
  };

  strictDeps = true;
  nativeBuildInputs = [
    patchelf
    xz
  ];
  dontUnpack = true;
  dontConfigure = true;
  dontBuild = true;
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out"
    # Drain the archive padding so xz can finish writing to the pipe on OpenBSD.
    xz -dc "$src" | tar --ignore-zeros -xf - --strip-components=1 -C "$out"
    for tool in cargo rustc rustdoc; do
      patchelf --set-interpreter ${stdenv.cc.libc}/libexec/ld.so "$out/bin/$tool"
    done
    # Rust copies the seed sysroot into stage0. Its private compiler crates
    # conflict with the ones built for rustdoc. Keep the standard library
    # metadata paired with .rlibs and the runtime driver in $out/lib.
    for artifact in "$out"/lib/rustlib/*/lib/librustc_*.{rmeta,so}; do
      if [[ ! -f "''${artifact%.*}.rlib" ]]; then
        rm "$artifact"
      fi
    done
    for library in "$out"/lib/*.so.* "$out"/lib/librustc_driver-*.so; do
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
    cat > hello/build.rs <<'EOF'
    fn main() {
        let rustc = std::env::var_os("RUSTC").unwrap();
        let status = std::process::Command::new(rustc).arg("--version").status().unwrap();
        assert!(status.success());
    }
    EOF
    cargo run --offline --manifest-path hello/Cargo.toml | grep -Fx 'Hello, world!'
    cargo doc --offline --manifest-path hello/Cargo.toml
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
