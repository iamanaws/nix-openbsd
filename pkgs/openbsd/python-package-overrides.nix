final: previous: {
  babel = previous.babel.overridePythonAttrs (old: {
    # The minimal interpreter has no bundled zoneinfo database.
    nativeCheckInputs = old.nativeCheckInputs ++ [ final.tzdata ];
  });
  filelock = previous.filelock.overridePythonAttrs (old: {
    # Python advertises access-nofollow on OpenBSD, but faccessat rejects the flag.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace tasks/capabilities.py \
        --replace-fail 'os.access in os.supports_follow_symlinks' \
          'os.access in os.supports_follow_symlinks and os.access(__file__, os.F_OK, follow_symlinks=False)'
    '';
  });
  mypy = previous.mypy.overridePythonAttrs (old: {
    # OpenBSD's psutil reports CPU counts but has no affinity API.
    postPatch = (old.postPatch or "") + ''
      substituteInPlace mypy/util.py \
        --replace-fail 'PSUTIL_AVAILABLE and sys.platform != "darwin"' \
          'PSUTIL_AVAILABLE and hasattr(psutil.Process, "cpu_affinity")'
    '';
    preCheck = (old.preCheck or "") + ''
      # The minimal interpreter omits test.support, used by mypyc's NamedTuple test.
      mkdir "$TMPDIR/stdlib"
      tar -xf ${final.python.src} -C "$TMPDIR/stdlib" --strip-components=2 \
        Python-${final.python.version}/Lib/test/{__init__.py,support}
      export PYTHONPATH="$TMPDIR/stdlib:$PYTHONPATH"

      # Yield without waiting for a timer tick on each refcount test iteration.
      substituteInPlace mypyc/test-data/run-async.test \
        --replace-fail 'platform.system() == "Windows"' 'platform.system() in ("Windows", "OpenBSD")'
    '';
  });
  # Skip pip's documentation dependencies in the native runtime.
  pip =
    (previous.pip.override {
      sphinx = {
        disabled = true;
      };
    }).overridePythonAttrs
      (old: {
        # Keep pip's bundled Python modules for sqlite-utils. Debundling pulls
        # in CherryPy's X server and memcached test fixtures on OpenBSD.
        dependencies = [ ];
        patches = builtins.filter (patch: baseNameOf (toString patch) != "vendor-fixes.patch") old.patches;
        postPatch = ''
          find -type f -name '*.exe' -delete
        '';
        # The recipe still installs man pages when Sphinx documentation is disabled.
        postInstall = builtins.replaceStrings [ "installManPage docs/build/man/*" ] [ "" ] old.postInstall;
      });
  sphinx = previous.sphinx.overridePythonAttrs (old: {
    # Only a test disabled by Nixpkgs on Python 3.14 needs lzma.
    preCheck = (old.preCheck or "") + ''
      substituteInPlace tests/test_util/test_util_typing.py \
        --replace-fail 'from lzma import LZMACompressor, LZMADecompressor' "" \
        --replace-fail 'def test_is_invalid_builtin_class() -> None:' \
          'def test_is_invalid_builtin_class() -> None:
          from lzma import LZMACompressor, LZMADecompressor'
    '';
  });
  sqlite-utils = (previous.sqlite-utils.override { hypothesis = null; }).overridePythonAttrs (old: {
    # Wait for the batch commit instead of assuming the child starts within one second.
    patches = (old.patches or [ ]) ++ [ ./sqlite-utils-batch-test.patch ];
    # Both test modules import the optional Hypothesis dependency.
    disabledTestPaths = (old.disabledTestPaths or [ ]) ++ [
      "tests/test_hypothesis.py"
      "tests/test_create_table_parser.py"
    ];
  });
  # Run psutil's tests without optional pytest UI/worker plugins.
  psutil =
    (previous.psutil.override {
      pytest-instafail = null;
      pytest-xdist = null;
    }).overrideAttrs
      (old: {
        patches = (old.patches or [ ]) ++ [ ./psutil-openbsd-no-swap.patch ];
        postPatch = old.postPatch + ''
          substituteInPlace pyproject.toml \
            --replace-fail '    "--instafail",' "" \
            --replace-fail '    "-p instafail",' "" \
            --replace-fail '    "-p xdist",' ""
        '';
      });
}
