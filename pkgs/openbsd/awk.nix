{
  mkDerivation,
  buildPackages,
  byacc,
}:
mkDerivation {
  path = "usr.bin/awk";
  extraNativeBuildInputs = [ byacc ];
  makeFlags = [ "HOSTCC=${buildPackages.stdenv.cc}/bin/${buildPackages.stdenv.cc.targetPrefix}cc" ];
  meta.mainProgram = "awk";
}
