{
  pkgs,
  nonce,
  outside,
  ports,
}:
let
  inherit (pkgs) lib;
  hook = name: event: ''
    ${lib.getExe' pkgs.python3 "python3"} -B ${./guard.py} ${
      lib.escapeShellArgs [
        name
        nonce
        outside
        ports
        event
      ]
    }
  '';
in
{
  # Keep downloads and normal package checks reusable. Only the instrumented
  # outputs must be built from scratch by the test daemon.
  instrument = name: old: {
    allowSubstitutes = false;
    preferLocalBuild = true;
    preUnpack = hook name "START" + (old.preUnpack or "");
    postFixup = (old.postFixup or "") + hook name "END";
  };

  metadata = buildSystem: package: {
    inherit buildSystem;
    inherit (package) drvPath version;
    outputs = lib.genAttrs package.outputs (output: (lib.getOutput output package).outPath);
    checks = package.doCheck or false;
    installChecks = package.doInstallCheck or false;
  };
}
