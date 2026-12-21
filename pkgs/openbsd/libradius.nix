{
  mkDerivation,
  libressl,
}:
mkDerivation {
  path = "lib/libradius";
  buildInputs = [ libressl ];

  preIncludes = ''
    mkdir -p "$out/include"
  '';
}
