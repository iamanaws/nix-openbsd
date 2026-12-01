{
  lib,
  mkDerivation,
  libcurses,
  libutil,
  perl,
  wrapperDir,
}:
mkDerivation {
  pname = "vi";
  path = "usr.bin/vi/build";
  extraPaths = [
    "usr.bin/Makefile.inc"
    "usr.bin/vi"
  ];
  outputs = [
    "out"
    "recover"
  ];
  buildInputs = [
    libcurses
    libutil
    perl
  ];
  postPatch = ''
    substituteInPlace "$BSDSRCDIR/usr.bin/vi/build/Makefile" \
      --replace-fail 'h: common/options.awk common/options.c' 'h: ../common/options.awk ../common/options.c' \
      --replace-fail 'h: ex/ex.awk ex/ex_cmd.c' 'h: ../ex/ex.awk ../ex/ex_cmd.c' \
      --replace-fail '/usr/libexec/vi.recover' "$recover/libexec/vi.recover"
    substituteInPlace "$BSDSRCDIR/usr.bin/vi/build/recover" \
      --replace-fail '/usr/sbin/sendmail' '${wrapperDir}/sendmail'
    substituteInPlace "$BSDSRCDIR/usr.bin/vi/common/recover.c" \
      --replace-fail '_PATH_SENDMAIL' '"${wrapperDir}/sendmail"'
  '';
  # bmake does not implement OpenBSD make's BUILDFIRST.
  preBuild = ''
    make options_def.h ex_def.h
  '';
  preInstall = ''
    mkdir -p "$recover/libexec"
  '';
  meta.mainProgram = "vi";
  meta.platforms = lib.platforms.openbsd;
}
