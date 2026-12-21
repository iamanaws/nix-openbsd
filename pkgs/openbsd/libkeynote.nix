{
  mkDerivation,
  byacc,
  flex,
  libressl,
}:
mkDerivation {
  path = "lib/libkeynote";
  buildInputs = [ libressl ];
  extraNativeBuildInputs = [
    byacc
    flex
  ];

  preIncludes = ''
    mkdir -p "$out/include"
  '';
}
