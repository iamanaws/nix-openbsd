{ lib, mkDerivation }:
mkDerivation {
  path = "sbin/nologin";
  meta.mainProgram = "nologin";
  meta.platforms = lib.platforms.openbsd;
}
