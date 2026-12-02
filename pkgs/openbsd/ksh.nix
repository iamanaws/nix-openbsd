{
  lib,
  mkDerivation,
  libcurses,
  withSystemRc ? false,
}:
mkDerivation {
  path = "bin/ksh";
  extraPaths = [ "lib/libc/gen/charclass.h" ];
  buildInputs = [ libcurses ];
  # The system supplies sh separately.
  makeFlags = [
    "LINKS="
    "MAN=ksh.1"
  ]
  ++ lib.optional withSystemRc "CPPFLAGS+=-DDEFAULT_ENV='\"/etc/kshrc\"'";

  passthru.shellPath = "/bin/ksh";
  meta.mainProgram = "ksh";
  meta.platforms = lib.platforms.openbsd;
}
