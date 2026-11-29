{ lib, mkDerivation }:
mkDerivation {
  path = "sbin/kbd";
  meta.mainProgram = "kbd";
  meta.platforms = lib.platforms.openbsd;
}
