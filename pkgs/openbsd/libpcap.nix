{
  mkDerivation,
  byacc,
  flex,
}:
mkDerivation {
  path = "lib/libpcap";
  extraPaths = [ "sys/net" ];
  extraNativeBuildInputs = [
    byacc
    flex
  ];

  preIncludes = ''
    mkdir -p "$out/include"
  '';
}
