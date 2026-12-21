{ mkDerivation }:
mkDerivation {
  path = "libexec/lockspool";
  extraPaths = [ "libexec/mail.local" ];
  makeFlags = [ "BINMODE=0555" ];
  meta.mainProgram = "lockspool";
}
