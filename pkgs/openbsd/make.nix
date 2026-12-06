{
  lib,
  mkDerivation,
  libutil,
  flex,
}:
mkDerivation {
  path = "usr.bin/make";
  extraPaths = [
    "share/mk"
    "regress/usr.bin/make"
  ];
  buildInputs = [ libutil ];
  makeFlags = [
    "HOSTCC=cc"
    "LIBUTIL="
    "LDSTATIC="
  ];
  postPatch = ''
    substituteInPlace usr.bin/make/pathnames.h \
      --replace-fail '"/usr/share/mk"' "\"$out/share/mk\""
  '';
  doCheck = true;
  checkTarget = "regress";

  postInstall = ''
    mkdir -p "$out/share/mk"
    make -C "$BSDSRCDIR/share/mk" BINDIR="$out/share" install
  '';

  doInstallCheck = true;
  nativeInstallCheckInputs = [ flex ];
  installCheckPhase = ''
    runHook preInstallCheck
    export PATH="$out/bin:$PATH"
    "$out/bin/make" -C "$BSDSRCDIR/regress/usr.bin/make" regress
    runHook postInstallCheck
  '';

  meta.mainProgram = "make";
  meta.platforms = lib.platforms.openbsd;
}
