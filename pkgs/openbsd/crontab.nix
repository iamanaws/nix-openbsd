{ mkDerivation }:
mkDerivation {
  path = "usr.bin/crontab";
  extraPaths = [ "usr.sbin/cron" ];

  makeFlags = [ "BINMODE=0555" ];

  meta.mainProgram = "crontab";
}
