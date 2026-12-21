{
  mkDerivation,
  libevent,
}:
mkDerivation {
  path = "usr.sbin/traceroute";
  buildInputs = [ libevent ];

  makeFlags = [ "BINMODE=0555" ];

  meta.mainProgram = "traceroute";
}
