{ lib, mkDerivation }:
mkDerivation {
  pname = "whereis";
  path = "usr.bin/which";

  # which.c selects the search path by the program name.
  makeFlags = [
    "PROG=whereis"
    "SRCS=which.c"
    "LINKS="
    "MAN=whereis.1"
  ];

  meta.mainProgram = "whereis";
  meta.platforms = lib.platforms.openbsd;
}
