{
  lib,
  mkDerivation,
  wrapperDir,
}:

mkDerivation {
  path = "usr.sbin/cron";

  postPatch = ''
    substituteInPlace "$BSDSRCDIR/usr.sbin/cron/config.h" \
      --replace-fail '#define MAILARG _PATH_SENDMAIL' '#define MAILARG "${wrapperDir}/sendmail"'
  '';

  meta.mainProgram = "cron";
  meta.platforms = lib.platforms.openbsd;
}
