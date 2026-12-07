{
  lib,
  stdenv,
  fetchpatch,
  nativeToolchain,
  rust,
  bootstrap,
}:
let
  portsPatch =
    file: hash:
    fetchpatch {
      name = "${file}.patch";
      url = "https://raw.githubusercontent.com/openbsd/ports/c944b2a12b5174d960fe29de2b911acb7ec6049f/lang/rust/patches/${file}";
      extraPrefix = "";
      inherit hash;
    };
in
lib.updateManyAttrsByPath [
  {
    path = [
      "packages"
      "prebuilt"
    ];
    update = _: {
      rustc = bootstrap;
      cargo = bootstrap;
    };
  }
  {
    path = [
      "packages"
      "stable"
    ];
    update =
      stable:
      stable.overrideScope (
        _: prev: {
          rustc-unwrapped =
            (prev.rustc-unwrapped.override {
              # Rust uses the system allocator on OpenBSD.
              rust-jemalloc-sys = null;
              llvmPackages = nativeToolchain.packages // {
                inherit (stdenv.cc) libunwind;
              };
              llvmShared = nativeToolchain.llvm;
              llvmSharedForBuild = nativeToolchain.llvm;
              llvmSharedForHost = nativeToolchain.llvm;
              llvmSharedForTarget = nativeToolchain.llvm;
            }).overrideAttrs
              (old: {
                patches = old.patches ++ [
                  # Enable branch protection and its assembly entry points as in ports.
                  (portsPatch "patch-compiler_rustc_session_src_options_rs" "sha256-55uz1mKsDsF9fF4racNQrVUk1KO+dml+lVvOjwszu4M=")
                  (portsPatch "patch-vendor_psm_src_arch_x86_64_s" "sha256-j5Q5y/n/+RUn5bhnwetkMJnCvAZyiu84hc8qv14eeyQ=")
                  # Use getexecpath(3) for std::env::current_exe.
                  (portsPatch "patch-library_std_src_sys_paths_unix_rs" "sha256-lDTDX8JTH88kDrSa0s5u/rJqujSL+5f6WNo+T+o/MgA=")
                ];
                postPatch = old.postPatch + ''
                  substituteInPlace vendor/psm-0.1.26/.cargo-checksum.json \
                    --replace-fail 656090fce2301392350d19fb36d6bcee893d637400c7dd4ac42e154b815361b8 \
                    257e79cebf896853146d7133fcb713de0c7cdfbf4ffdf0df2aaa27adc7e43ee9
                '';
                # The native LLVM backend builds for X86 only.
                configureFlags = map (
                  flag:
                  if lib.hasPrefix "--target=" flag then
                    "--target=${stdenv.hostPlatform.rust.rustcTargetSpec}"
                  else
                    flag
                ) old.configureFlags;
              });
        }
      );
  }
] rust
