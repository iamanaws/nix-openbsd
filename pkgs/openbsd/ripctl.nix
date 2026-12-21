{ mkDerivation }:
mkDerivation {
  path = "usr.sbin/ripctl";
  extraPaths = [ "usr.sbin/ripd" ];

  meta.mainProgram = "ripctl";
}
