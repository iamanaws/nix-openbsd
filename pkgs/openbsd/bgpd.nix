{
  mkDerivation,
  byacc,
}:
mkDerivation {
  path = "usr.sbin/bgpd";
  extraNativeBuildInputs = [ byacc ];

  meta.mainProgram = "bgpd";
}
