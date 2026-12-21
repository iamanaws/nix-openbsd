{ mkDerivation }:
mkDerivation {
  path = "sbin/ping";

  makeFlags = [ "BINMODE=0555" ];

  meta.mainProgram = "ping";
}
