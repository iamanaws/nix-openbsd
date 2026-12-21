{
  lib,
  mkDerivation,
  buildPackages,
  byacc,
  libevent,
  libradius,
  libressl,
}:
mkDerivation {
  path = "sbin/iked";
  buildInputs = [
    libevent
    libradius
    libressl
  ];
  extraNativeBuildInputs = [
    buildPackages.bash
    byacc
  ];

  makeFlags = [ "LIBRADIUS=" ];

  postPatch = ''
    substituteInPlace "$BSDSRCDIR/sbin/iked/Makefile" \
      --replace-fail "/bin/sh" "${lib.getExe buildPackages.bash}"
  '';

  meta.mainProgram = "iked";
}
