{
  mkDerivation,
  byacc,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/acme-client";
  buildInputs = [ libressl ];
  extraNativeBuildInputs = [ byacc ];

  meta.mainProgram = "acme-client";
}
