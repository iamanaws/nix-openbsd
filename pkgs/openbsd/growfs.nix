{
  mkDerivation,
  libutil,
}:
mkDerivation {
  path = "sbin/growfs";
  buildInputs = [ libutil ];
  postPatch = ''
    sed -i '/DPADD/d' "$BSDSRCDIR/sbin/growfs/Makefile"
  '';
  meta.mainProgram = "growfs";
}
