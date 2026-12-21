{
  lib,
  mkDerivation,
  buildPackages,
  libkeynote,
  libressl,
}:
mkDerivation {
  path = "sbin/isakmpd";
  buildInputs = [
    libkeynote
    libressl
  ];
  extraNativeBuildInputs = [ buildPackages.bash ];

  makeFlags = [ "LIBKEYNOTE=" ];

  postPatch = ''
    substituteInPlace "$BSDSRCDIR/sbin/isakmpd/Makefile" \
      --replace-fail "/bin/sh" "${lib.getExe buildPackages.bash}"
  '';

  meta.mainProgram = "isakmpd";
}
