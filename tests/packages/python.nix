{
  lib,
  python3,
  python3Packages,
  runCommand,
  sqlite-utils,
}:
{
  sqlite-utils =
    runCommand "openbsd-sqlite-utils-checks"
      {
        nativeBuildInputs = [ sqlite-utils ];
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        ${lib.getExe python3} ${./sqlite-utils.py}
        touch "$out"
      '';

  cffi-callbacks = python3Packages.cffi.overridePythonAttrs {
    doCheck = true;
    # Legacy ffi.callback() needs writable executable memory, rejected by OpenBSD.
    enabledTestPaths = [ "testing/cffi1/test_recompiler.py" ];
    enabledTests = [ "extern_python" ];
  };
}
