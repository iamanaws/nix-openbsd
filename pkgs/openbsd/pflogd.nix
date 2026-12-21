{
  mkDerivation,
  libpcap,
}:
mkDerivation {
  path = "sbin/pflogd";
  extraPaths = [ "lib/libpcap" ];
  buildInputs = [ libpcap ];

  makeFlags = [ "LIBPCAP=" ];

  meta.mainProgram = "pflogd";
}
