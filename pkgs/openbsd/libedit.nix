{
  mkDerivation,
  libcurses,
}:
mkDerivation {
  path = "lib/libedit";
  buildInputs = [ libcurses ];

  preIncludes = ''
    mkdir -p "$out/include"
  '';
}
