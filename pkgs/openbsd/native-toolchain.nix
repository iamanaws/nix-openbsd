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
  isLLVM22 = lib.versionAtLeast llvmPackages.libllvm.version "22";
  llvm22Patches = [
    ./llvm-openbsd-cas-sync.patch
    ./llvm-lit-resource-limits.patch
    ./llvm-orc-example-jit-model.patch
  ];
  packages = (llvmPackages.override buildTools).overrideScope (
    final: previous:
    {
      # TableGen must use this native scope's build tools too.
      buildLlvmPackages = final;
      tblgen = previous.tblgen.overrideAttrs (old: {
        # TableGen doesn't use CAS, ORC or lit.
        patches =
          let
            unused = map toString (llvm22Patches ++ [ ./llvm-openbsd-orc-ibt.patch ]);
          in
          builtins.filter (patch: !(builtins.elem (toString patch) unused)) old.patches;
        # config.guess requires OpenBSD's arch command, absent from the build environment.
        cmakeFlags = old.cmakeFlags ++ [
          (lib.cmakeFeature "LLVM_HOST_TRIPLE" pkgs.stdenv.hostPlatform.config)
        ];
      });
      libllvm = (previous.libllvm.override { enablePolly = false; }).overrideAttrs (old: {
        patches =
          old.patches
          ++ [
            ./llvm-interpreter-roundeven.patch
            # Local ORC fix. The JITLink jump stub follows LLD's IntelIBT::writePlt:
            # https://github.com/llvm/llvm-project/blob/llvmorg-21.1.8/lld/ELF/Arch/X86_64.cpp#L1256-L1266
            ./llvm-openbsd-orc-ibt.patch
            (if isLLVM22 then ./llvm-openbsd-wait-timeout-22.patch else ./llvm-openbsd-wait-timeout.patch)
          ]
          ++ lib.optionals isLLVM22 llvm22Patches;
        # Use the tested interpreter with psutil for LLVM's test runner.
        nativeBuildInputs =
          builtins.filter (input: !(lib.hasPrefix "python3" (lib.getName input))) old.nativeBuildInputs
          ++ [ python3 ];
        cmakeFlags =
          old.cmakeFlags
          ++ [
            "-DLLVM_TARGETS_TO_BUILD=${llvmTargets}"
            "-DLLVM_PARALLEL_LINK_JOBS=1"
          ]
          # Concurrent AMDGPU TableGen jobs exhaust the 8 GiB builder.
          ++ lib.optional (llvmTargets == "all") "-DLLVM_RAM_PER_TABLEGEN_JOB=4096";
        postPatch = (old.postPatch or "") + ''
          # Allow worker startup under load. The slow max-time input sleeps for 60 seconds.
          substituteInPlace utils/lit/tests/max-time.py \
            --replace-fail '--max-time=5' '--max-time=30'
          substituteInPlace utils/lit/tests/timeout-hang.py \
            --replace-fail '%{grace_period}=5' '%{grace_period}=15' \
            --replace-fail '%{hard_timeout}=15' '%{hard_timeout}=45'
        '';
      });
      libclang = (previous.libclang.override { enableClangToolsExtra = false; }).overrideAttrs (old: {
        patches = old.patches ++ [
          ./clang-openbsd-static-pie.patch
          ./clang-openbsd-no-pie.patch
          ./clang-openbsd-lld-emulation.patch
        ];
        cmakeFlags = old.cmakeFlags ++ [
          "-DLLVM_PARALLEL_LINK_JOBS=1"
          "-DCLANG_DEFAULT_LINKER=lld"
        ];
      });
      lld = previous.lld.overrideAttrs (old: {
        patches = old.patches ++ [ ./lld-openbsd-library-search.patch ];
        cmakeFlags = old.cmakeFlags ++ [ "-DLLVM_PARALLEL_LINK_JOBS=1" ];
      });
    }
    // lib.optionalAttrs isLLVM22 {
      compiler-rt-no-libc = previous.compiler-rt-no-libc.overrideAttrs (old: {
        # The pinned recipe removes OpenBSD's assert/static_assert macros.
        env = old.env // {
          NIX_CFLAGS_COMPILE = old.env.NIX_CFLAGS_COMPILE + " -idirafter ${pkgs.openbsd.include}/include";
        };
        postPatch = (old.postPatch or "") + ''
          sed -i '1i#include <assert.h>' lib/builtins/cpu_model/x86.c lib/builtins/clear_cache.c
        '';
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
