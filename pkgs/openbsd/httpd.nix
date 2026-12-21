{
  mkDerivation,
  byacc,
  libevent,
  libressl,
}:
mkDerivation {
  path = "usr.sbin/httpd";

  buildInputs = [
    libevent
    libressl
  ];

  extraNativeBuildInputs = [ byacc ];

  env.NIX_CFLAGS_COMPILE = "-include stdlib.h";

  postPatch = ''
    # Nix store programs cannot be relinked in place at boot.
    sed -i '/^RELINK=/d' "$BSDSRCDIR/usr.sbin/httpd/Makefile"
  '';

  meta.mainProgram = "httpd";
}
