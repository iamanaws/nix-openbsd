{
  mkDerivation,
  byacc,
}:
mkDerivation {
  path = "sbin/ipsecctl";
  extraNativeBuildInputs = [ byacc ];

  env.NIX_CFLAGS_COMPILE = "-include stdlib.h";

  meta.mainProgram = "ipsecctl";
}
