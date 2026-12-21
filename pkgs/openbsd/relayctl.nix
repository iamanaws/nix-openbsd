{
  mkDerivation,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/relayctl";
  extraPaths = [ "usr.sbin/relayd" ];

  buildInputs = [ libressl ];

  meta.mainProgram = "relayctl";
}
