{
  pkgs,
  python3,
  llvmPackages ? pkgs.llvmPackages,
  llvmTargets ? "X86",
  tools ? pkgs.stdenv.__bootPackages,
}:
let
  inherit (pkgs) lib;
  buildTools =
    (import ./bootstrap-build-tools.nix {
      pkgs = tools;
      inherit python3;
    })
    // {
      python3Minimal = python3;
    };
  isLLVM22 = lib.versions.major llvmPackages.libllvm.version == "22";
  # TableGen doesn't use CAS, ORC or lit.
  llvmOnlyPatches = [
    ./llvm-openbsd-orc-ibt.patch
    (if isLLVM22 then ./llvm22-orc-epc.patch else ./llvm23-orc-epc.patch)
    ./llvm-openbsd-cas-sync.patch
    ./llvm-orc-example-jit-model.patch
  ]
  ++ lib.optional isLLVM22 ./llvm22-lit-infinity.patch
  ++ [ ./llvm-lit-resource-limits.patch ];
  packages = (llvmPackages.override buildTools).overrideScope (
    final: previous: {
      # TableGen must use this native scope's build tools too.
      buildLlvmPackages = final;
      tblgen = previous.tblgen.overrideAttrs (old: {
        patches = lib.subtractLists llvmOnlyPatches old.patches;
        # config.guess requires OpenBSD's arch command, absent from the build environment.
        cmakeFlags = old.cmakeFlags ++ [
          (lib.cmakeFeature "LLVM_HOST_TRIPLE" pkgs.stdenv.hostPlatform.config)
        ];
      });
      # Keep interactive line editing out of the bootstrap closure.
      libllvm =
        (previous.libllvm.override {
          enablePolly = false;
          enableLibedit = false;
        }).overrideAttrs
          (old: {
            patches =
              old.patches
              ++ [
                ./llvm-interpreter-roundeven.patch
                ./llvm-openbsd-wait-timeout.patch
              ]
              ++ llvmOnlyPatches;
            # Use the tested interpreter with psutil for LLVM's test runner.
            nativeBuildInputs =
              builtins.filter (input: !(lib.hasPrefix "python3" (lib.getName input))) old.nativeBuildInputs
              ++ [ python3 ];
            cmakeFlags =
              old.cmakeFlags
              ++ [
                "-DCMAKE_BUILD_RPATH_USE_ORIGIN=ON"
                "-DLLVM_TARGETS_TO_BUILD=${llvmTargets}"
                "-DLLVM_PARALLEL_LINK_JOBS=1"
              ]
              # Concurrent AMDGPU TableGen jobs exhaust the 8 GiB builder.
              ++ lib.optional (llvmTargets == "all") "-DLLVM_RAM_PER_TABLEGEN_JOB=4096";
            postPatch = (old.postPatch or "") + ''
              # OpenBSD's 512 KiB pthread stack runs out before dsymutil can
              # diagnose recursive DWARF. Use LLVM's 8 MiB Darwin worker stack.
              substituteInPlace lib/Support/Threading.cpp \
                --replace-fail '#if defined(__APPLE__)' '#if defined(__APPLE__) || defined(__OpenBSD__)'
              # Parallel DWARF linking also uses parallelFor's separate worker pool.
              substituteInPlace lib/Support/Parallel.cpp \
                --replace-fail '#include <thread>' '#include "llvm/Support/thread.h"' \
                --replace-fail 'std::thread' 'llvm::thread' \
                --replace-fail 'std::this_thread' 'llvm::this_thread'
              # Allow worker startup under load. The slow max-time input sleeps for 60 seconds.
              substituteInPlace utils/lit/tests/max-time.py \
                --replace-fail '--max-time=5' '--max-time=30'
              substituteInPlace utils/lit/tests/timeout-hang.py \
                --replace-fail '%{grace_period}=5' '%{grace_period}=15' \
                --replace-fail '%{hard_timeout}=15' '%{hard_timeout}=45'
            '';
            # check-all needs the actual source and object directories. Relink
            # llvm-config with stable paths when Ninja installs the tools.
            preInstall = (old.preInstall or "") + ''
              substituteInPlace tools/llvm-config/BuildVariables.inc \
                --replace-fail "''${NIX_BUILD_TOP:?}/" /build/
            '';
          });
      libclang = (previous.libclang.override { enableClangToolsExtra = false; }).overrideAttrs (old: {
        patches =
          old.patches
          ++ lib.optionals isLLVM22 [
            ./clang-openbsd-static-pie.patch
            ./clang-openbsd-no-pie.patch
          ]
          ++ [ ./clang-openbsd-lld-emulation.patch ];
        cmakeFlags = old.cmakeFlags ++ [
          "-DLLVM_PARALLEL_LINK_JOBS=1"
          "-DCLANG_DEFAULT_LINKER=lld"
          "-DCMAKE_BUILD_RPATH_USE_ORIGIN=ON"
        ];
      });
      lld = previous.lld.overrideAttrs (old: {
        patches = old.patches ++ [ ./lld-openbsd-library-search.patch ];
        cmakeFlags = old.cmakeFlags ++ [ "-DLLVM_PARALLEL_LINK_JOBS=1" ];
      });
    }
  );
in
{
  inherit packages;
  inherit (packages) llvm lld;
  clang = packages.clang-unwrapped;
  bintools = packages.bintools-unwrapped;
}
