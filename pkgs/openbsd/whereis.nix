{ lib, mkDerivation }:
mkDerivation {
  pname = "whereis";
  path = "usr.bin/which";

  patches = [ ./whereis-path.patch ];

  makeFlags = [
    "PROG=whereis"
    "SRCS=which.c"
    "LINKS="
    "MAN=whereis.1"
  ];

  meta.mainProgram = "whereis";
  meta.platforms = lib.platforms.openbsd;
}
