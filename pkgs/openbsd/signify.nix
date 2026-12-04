{
  lib,
  mkDerivation,
  libutil,
}:
mkDerivation {
  path = "usr.bin/signify";
  buildInputs = [ libutil ];
  meta.mainProgram = "signify";
  meta.platforms = lib.platforms.openbsd;
}
