{
  pkgs,
  nix,
  cacert,
}:
let
  closure = pkgs.closureInfo {
    rootPaths = [
      nix
      cacert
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
    substitute ${nix.src}/packaging/scripted-installer/install-nix-from-tarball.sh upstream-install \
      --subst-var-by nix ${nix} \
      --subst-var-by cacert ${cacert} \
      --replace-fail 'find "$dest/store/$i" -depth -exec touch -hmd "@1" {} +' ""
    cat upstream-install >> ${name}/install
    chmod +x ${name}/install
    while read -r path; do
      cp -a "$path" ${name}/store/
    done < ${closure}/store-paths
    # OpenBSD tar and cp -p preserve store mtimes, including on symlinks.
    tar --sort=name --owner=0 --group=0 --mtime='@1' \
      -cf - ${name} | gzip -n > $out/${name}.tar.gz
    echo "file binary-dist $out/${name}.tar.gz" > $out/nix-support/hydra-build-products
  ''
