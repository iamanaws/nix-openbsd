{
  lib,
  stdenvNoCC,
  writeShellApplication,
  python3,
  curl,
  signify,
}:
let
  src = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ./update.py
      (lib.fileset.fileFilter (file: builtins.match "openbsd-[0-9]+-base\\.pub" file.name != null) ./.)
      ../../pkgs/openbsd/releases.json
      ../../pkgs/openbsd/errata
    ];
  };
in
writeShellApplication {
  name = "update-errata";
  runtimeInputs = [
    curl
    signify
  ];
  # ShellCheck needs a GHC bootstrap on the build platform.
  checkPhase =
    if stdenvNoCC.buildPlatform.isOpenBSD then
      ''
        runHook preCheck
        ${stdenvNoCC.shellDryRun} "$target"
        runHook postCheck
      ''
    else
      null;
  text = ''
    exec ${python3.interpreter} ${src}/tools/errata/update.py "$@"
  '';
}
