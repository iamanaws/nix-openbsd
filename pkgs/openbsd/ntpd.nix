{
  mkDerivation,
  byacc,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/ntpd";
  buildInputs = [ libressl ];
  extraNativeBuildInputs = [ byacc ];

  meta.mainProgram = "ntpd";
}
