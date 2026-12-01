{
  pkgs,
  bootstrap,
}:
{
  packages = import ./consumer.nix {
    inherit pkgs;
    python = pkgs.python3.withPackages (ps: [
      ps.cffi
      ps.setuptools
    ]);
    # Compare paths without making the cross-built seeds test dependencies.
    disallowedRequisites = pkgs.lib.unique (
      builtins.concatMap (
        p:
        map builtins.unsafeDiscardStringContext (
          builtins.filter (v: builtins.isString v && pkgs.lib.hasPrefix "/nix/store/" v) (
            builtins.attrValues p
          )
        )
      ) (builtins.attrValues bootstrap)
    );
  };
  sqlite-utils =
    pkgs.runCommand "openbsd-sqlite-utils-checks"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.sqlite-utils
        ];
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        python3 ${./sqlite-utils.py}
        touch "$out"
      '';
  # Keep upstream test adjustments separate from the cached package recipes.
  libevent = pkgs.libevent.overrideAttrs (old: {
    doCheck = true;
    patches = old.patches ++ [
      ./libevent-getaddrinfo.patch
      ./libevent-dns.patch
    ];
    # The nameserver initialization test needs a resolv.conf in the build sandbox.
    postPatch =
      let
        resolvConf = pkgs.writeText "test-resolv.conf" "nameserver 127.0.0.1\n";
      in
      (old.postPatch or "")
      + ''
        substituteInPlace evdns.c \
          --replace-fail 'opts, "/etc/resolv.conf"' 'opts, "${resolvConf}"'
      '';
    nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ pkgs.python3 ];
    preCheck = (old.preCheck or "") + ''
      patchShebangs test/check-dumpevents.py
    '';
  });
  cffi-callbacks = pkgs.python3Packages.cffi.overridePythonAttrs {
    doCheck = true;
    # Legacy ffi.callback() needs writable executable memory, rejected by OpenBSD.
    enabledTestPaths = [ "testing/cffi1/test_recompiler.py" ];
    enabledTests = [ "extern_python" ];
  };
}
