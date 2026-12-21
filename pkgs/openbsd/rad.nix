{
  mkDerivation,
  byacc,
  libevent,
}:
mkDerivation {
  path = "usr.sbin/rad";
  buildInputs = [ libevent ];
  extraNativeBuildInputs = [ byacc ];

  env.NIX_CFLAGS_COMPILE = "-include stdlib.h";

  meta.mainProgram = "rad";
}
