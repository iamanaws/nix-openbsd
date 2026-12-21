{ mkDerivation }:
mkDerivation {
  path = "usr.bin/hexdump";

  # Coreutils already supplies od.
  makeFlags = [
    "LINKS="
    "MAN=hexdump.1"
  ];

  meta.mainProgram = "hexdump";
}
