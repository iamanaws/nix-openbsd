{
  lib,
  mkDerivation,
  libcurses,
}:
mkDerivation {
  path = "bin/ksh";
  extraPaths = [ "lib/libc/gen/charclass.h" ];
  buildInputs = [ libcurses ];
  # The system supplies sh separately.
  makeFlags = [
    "LINKS="
    "MAN=ksh.1"
  ];

  passthru.shellPath = "/bin/ksh";
  meta.mainProgram = "ksh";
  meta.platforms = lib.platforms.openbsd;
}
