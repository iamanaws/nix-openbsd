{
  mkDerivation,
  byacc,
  libevent,
}:
mkDerivation {
  path = "usr.sbin/ripd";
  buildInputs = [ libevent ];
  extraNativeBuildInputs = [ byacc ];

  env.NIX_CFLAGS_COMPILE = "-include stdlib.h";

  meta.mainProgram = "ripd";
}
