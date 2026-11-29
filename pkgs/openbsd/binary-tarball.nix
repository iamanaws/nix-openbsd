{
  pkgs,
  nix,
  cacert,
}:
let
  # Assemble native outputs on the image host without building guest packages.
  guestPath =
    package:
    let
      path = builtins.unsafeDiscardStringContext package.outPath;
    in
    builtins.appendContext path { "${path}".path = true; };
  nixPath = guestPath nix;
  cacertPath = guestPath cacert;
  closure = pkgs.closureInfo {
    rootPaths = [
      nixPath
      cacertPath
    ];
  };
  name = "nix-${nix.version}-x86_64-openbsd";
in
pkgs.runCommand "${name}-binary-tarball"
  {
    nativeBuildInputs = [
      pkgs.gnutar
      pkgs.gzip
    ];
    passthru.filename = "${name}.tar.gz";
  }
  ''
    mkdir -p ${name}/store $out/nix-support
    cp ${closure}/registration ${name}/.reginfo
    cp ${./installer-checks.sh} ${name}/install
    chmod u+w ${name}/install
    substitute ${nix.src}/scripts/install-nix-from-tarball.sh upstream-install \
      --subst-var-by nix ${nixPath} \
      --subst-var-by cacert ${cacertPath}
    substituteInPlace upstream-install \
      --replace-fail '[ "$OS" = "Darwin" ] || [ "$OS" = "FreeBSD" ]; then' \
        '[ "$OS" = "Darwin" ] || [ "$OS" = "FreeBSD" ] || [ "$OS" = "OpenBSD" ]; then'
    cat upstream-install >> ${name}/install
    chmod +x ${name}/install
    while read -r path; do
      cp -a "$path" ${name}/store/
    done < ${closure}/store-paths
    tar --sort=name --owner=0 --group=0 --mtime='1970-01-01' \
      -cf - ${name} | gzip -n > $out/${name}.tar.gz
    echo "file binary-dist $out/${name}.tar.gz" > $out/nix-support/hydra-build-products
  ''
