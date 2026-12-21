{
  mkDerivation,
  byacc,
  libevent,
  libressl,
}:
mkDerivation {
  path = "sbin/unwind";
  buildInputs = [
    libevent
    libressl
  ];
  extraNativeBuildInputs = [ byacc ];

  env.NIX_CFLAGS_COMPILE = "-include stdlib.h -include string.h";

  preBuild = ''
    yacc -o parse.c parse.y
  '';

  meta.mainProgram = "unwind";
}
