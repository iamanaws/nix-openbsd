{ mkDerivation }:
mkDerivation {
  path = "usr.sbin/ospfctl";
  extraPaths = [ "usr.sbin/ospfd" ];

  meta.mainProgram = "ospfctl";
}
