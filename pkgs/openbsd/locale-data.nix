{
  mkDerivation,
  mklocale,
}:
mkDerivation {
  pname = "locale-data-openbsd";
  path = "share/locale/ctype";
  noCC = true;
  nativeBuildInputs = [ mklocale ];
  buildPhase = ''
    runHook preBuild
    mklocale -o LC_CTYPE share/locale/ctype/en_US.UTF-8.src
    runHook postBuild
  '';
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/share/locale/UTF-8"
    cp LC_CTYPE "$out/share/locale/UTF-8/LC_CTYPE"
    runHook postInstall
  '';
}
