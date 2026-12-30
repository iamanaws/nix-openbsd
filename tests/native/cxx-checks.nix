{
  lib,
  libcxx,
  llvmSrc,
  python3,
}:
(libcxx.override { inherit python3; }).overrideAttrs (old: {
  doCheck = true;
  # Offset hunks in the inherited locale patch leave a .orig file that the
  # module map test mistakes for another header.
  patchFlags = (old.patchFlags or [ "-p1" ]) ++ [ "--no-backup-if-mismatch" ];
  patches = (old.patches or [ ]) ++ [ ./libcxx-openbsd-test-features.patch ];
  postUnpack = (old.postUnpack or "") + ''
    # The ABI tests compare demanglers; Nixpkgs' source subset omits these files.
    mkdir -p "$sourceRoot/llvm/include/llvm/Testing"
    cp -r ${llvmSrc}/llvm/include/llvm/Demangle "$sourceRoot/llvm/include/llvm/"
    cp -r ${llvmSrc}/llvm/include/llvm/Testing/Demangle "$sourceRoot/llvm/include/llvm/Testing/"
  '';
  postPatch = (old.postPatch or "") + ''
    # Both suites create threads faster than OpenBSD's reaper can reclaim them
    # when run together. Share one lit slot, keeping each test multithreaded.
    for suite in atomics.ref atomics.types.generic/atomics.types.float; do
      cat > "../libcxx/test/std/atomics/$suite/lit.local.cfg" <<'EOF'
    lit_config.parallelism_groups["openbsd-atomic-stress"] = 1
    config.parallelism_group = "openbsd-atomic-stress"
    EOF
    done
    # OpenBSD's polling fallback takes more than 30 minutes for all 20 runs.
    # Give each pair its own lit timeout, keeping all eight waiters and 10,000
    # iterations per run. Limit concurrent batches on the eight-CPU guest.
    waitDir=../libcxx/test/std/atomics/atomics.types.operations/atomics.types.operations.wait
    mkdir "$waitDir/lost_wakeup"
    mv "$waitDir/lost_wakeup.pass.cpp" "$waitDir/lost_wakeup.cpp.in"
    for first in {0..18..2}; do
      substitute "$waitDir/lost_wakeup.cpp.in" "$waitDir/lost_wakeup/$first.pass.cpp" \
        --replace-fail 'int run = 0; run < 20;' "int run = $first; run < $((first + 2));"
    done
    cat > "$waitDir/lost_wakeup/lit.local.cfg" <<'EOF'
    lit_config.parallelism_groups["openbsd-lost-wakeup"] = 2
    config.parallelism_group = "openbsd-lost-wakeup"
    EOF
    # OpenBSD accepts arbitrary bare locale names, but rejects unknown encodings.
    substituteInPlace ../libcxx/test/selftest/dsl/dsl.sh.py \
      --replace-fail '"forsurethisisnotanexistinglocale"' \
        '"forsurethisisnotanexistinglocale.INVALID"'
    substituteInPlace ../libcxx/test/std/localization/locales/locale/locale.cons/char_pointer.pass.cpp \
      --replace-fail '"spazbot"' '"spazbot.INVALID"'
    # fchmodat can change symlink permissions without following the link.
    substituteInPlace ../libcxx/test/std/input.output/filesystems/fs.op.funcs/fs.op.permissions/permissions.pass.cpp \
      --replace-fail 'defined(__NetBSD__) || defined(_AIX)' \
        'defined(__NetBSD__) || defined(__OpenBSD__) || defined(_AIX)'
  '';
  cmakeFlags = old.cmakeFlags ++ [
    "-DLIBCXX_INSTALL_INCLUDE_DIR=include/c++/v1"
    "-DLIBCXXABI_INSTALL_INCLUDE_DIR=include/c++/v1"
  ];
  preConfigure = (old.preConfigure or "") + ''
    # run.py clears the environment; filesystem tests need mkdir, chmod and rm.
    executor="${lib.getExe' python3 "python3"} $PWD/../libcxx/utils/run.py --env PATH=$PATH"
    cmakeFlagsArray+=(
      "-DLLVM_LIT_ARGS=-sv -j$NIX_BUILD_CORES --timeout=1800"
      "-DLIBCXX_TEST_PARAMS=executor=$executor"
      "-DLIBCXXABI_TEST_PARAMS=executor=$executor"
    )
  '';
  checkPhase = ''
    runHook preCheck
    # Tests select their own hardening modes; keep the other hardening flags.
    for flagVar in "''${!NIX_HARDENING_ENABLE@}"; do
      flags=''${!flagVar}
      flags=''${flags//libcxxhardeningfast/}
      flags=''${flags//libcxxhardeningextensive/}
      export "$flagVar=$flags"
    done
    failed=0
    for target in check-cxxabi check-cxx; do
      ninja -j"$NIX_BUILD_CORES" "$target" || failed=1
    done
    test "$failed" -eq 0
    runHook postCheck
  '';
})
