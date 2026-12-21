{
  mkDerivation,
  byacc,
  libagentx,
  libevent,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/relayd";

  buildInputs = [
    libagentx
    libevent
    libressl
  ];

  extraNativeBuildInputs = [ byacc ];

  env.NIX_CFLAGS_COMPILE = "-include stdlib.h";

  meta.mainProgram = "relayd";
}
