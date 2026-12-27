{
  pkgs,
  stdenv,
  compiler-rt,
}:
let
  buildTools = (import ./bootstrap-build-tools.nix { inherit pkgs; }) // {
    # config.guess relies on OpenBSD's arch command, which is not in the seed.
    devExtraCmakeFlags = [
      "-DLLVM_DEFAULT_TARGET_TRIPLE=${stdenv.hostPlatform.config}"
      "-DCMAKE_BUILD_RPATH_USE_ORIGIN=ON"
    ];
  };
  # Do not link a runtime against its seed copy while rebuilding it.
  withoutCxx =
    unwind:
    pkgs.overrideCC stdenv (
      stdenv.cc.override (old: {
        libcxx = null;
        extraPackages = [ compiler-rt ] ++ pkgs.lib.optional (unwind != null) unwind;
        nixSupport = old.nixSupport // {
          cc-cflags = [
            "-nostdlib++"
          ]
          ++ map (
            flag: if flag == "--unwindlib=libunwind" && unwind == null then "--unwindlib=none" else flag
          ) (builtins.filter (flag: flag != "-lunwind" || unwind != null) old.nixSupport.cc-cflags);
          cc-ldflags = pkgs.lib.optional (unwind != null) "-L${unwind}/lib";
        };
      })
    );
  libunwind =
    (pkgs.llvmPackages.libunwind.override (
      buildTools
      // {
        stdenv = withoutCxx null;
        # The test installation must redirect headers along with the library.
        devExtraCmakeFlags = buildTools.devExtraCmakeFlags ++ [
          "-DLIBUNWIND_INSTALL_INCLUDE_DIR=include"
        ];
      }
    )).overrideAttrs
      (old: {
        sourceRoot = old.src.name;
        patchFlags = [ "-p0" ];
        patches = (old.patches or [ ]) ++ [
          ./libunwind-resume-test.patch
          ./libunwind-openbsd-signal-tests.patch
        ];
        postPatch = (old.postPatch or "") + ''
          # Both main and the callback in this x86-64 assembly test need IBT landing pads.
          substituteInPlace libunwind/test/remember_state_leak.pass.sh.s \
            --replace-fail 'callback:' $'callback:\n    endbr64' \
            --replace-fail '.cfi_startproc' $'.cfi_startproc\n    endbr64'
          cd runtimes
        '';
        doCheck = true;
        checkTarget = "check-unwind";
        preConfigure = (old.preConfigure or "") + ''
          cmakeFlagsArray+=("-DLLVM_LIT_ARGS=-sv --show-xfail -j$NIX_BUILD_CORES")
        '';
      });
  libcxx =
    (pkgs.llvmPackages.libcxx.override (
      buildTools
      // {
        inherit libunwind;
        stdenv = withoutCxx libunwind;
      }
    )).overrideAttrs
      (old: {
        # OpenBSD's futex operation numbers differ from Linux's.
        patches = (old.patches or [ ]) ++ [
          ./libcxxabi-openbsd-futex.patch
          ./libcxx-openbsd-mbstate.patch
          ./libcxx-openbsd-locale-headers.patch
          ./libcxx-openbsd-remove-all.patch
        ];
      });
in
{
  inherit libunwind libcxx;
}
