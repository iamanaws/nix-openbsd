{
  mkDerivation,
  libpcap,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/tcpdump";
  extraPaths = [
    "lib/libpcap"
    "sbin/pfctl"
    "sys/net"
    "usr.sbin/hostapd"
  ];
  buildInputs = [
    libpcap
    libressl
  ];

  makeFlags = [ "LIBPCAP=" ];

  meta.mainProgram = "tcpdump";
}
