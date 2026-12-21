{
  lib,
  mkDerivation,
  gnutar,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/ikectl";
  extraPaths = [ "sbin/iked" ];
  buildInputs = [
    gnutar
    libressl
  ];

  postPatch = ''
    substituteInPlace "$BSDSRCDIR/usr.sbin/ikectl/ikeca.c" \
      --replace-fail '"/usr/bin/openssl"' '"${lib.getExe' libressl "openssl"}"' \
      --replace-fail '"/bin/tar"' '"${lib.getExe gnutar}"'
  '';

  meta.mainProgram = "ikectl";
}
