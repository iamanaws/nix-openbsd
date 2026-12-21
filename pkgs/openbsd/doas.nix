{
  mkDerivation,
  byacc,
}:
mkDerivation {
  path = "usr.bin/doas";
  extraNativeBuildInputs = [ byacc ];

  makeFlags = [ "BINMODE=0555" ];

  meta.mainProgram = "doas";
}
