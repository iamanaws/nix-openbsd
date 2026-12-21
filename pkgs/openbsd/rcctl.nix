{
  lib,
  mkDerivation,
  bsdSetupHook,
  oksh,
}:
mkDerivation {
  path = "usr.sbin/rcctl";
  noCC = true;
  nativeBuildInputs = [ bsdSetupHook ];
  dontBuild = true;
  skipIncludesPhase = true;
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/bin"
    install -m755 "$BSDSRCDIR/usr.sbin/rcctl/rcctl.sh" "$out/bin/rcctl"
    substituteInPlace "$out/bin/rcctl" --replace-fail '#!/bin/ksh' '#!${lib.getExe oksh}'
    runHook postInstall
  '';
  meta.mainProgram = "rcctl";
}
