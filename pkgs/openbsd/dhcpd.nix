{
  mkDerivation,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/dhcpd";
  buildInputs = [ libressl ];

  meta.mainProgram = "dhcpd";
}
