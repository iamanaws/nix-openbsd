{ mkDerivation }:
mkDerivation {
  path = "usr.sbin/bgpctl";
  extraPaths = [ "usr.sbin/bgpd" ];

  meta.mainProgram = "bgpctl";
}
