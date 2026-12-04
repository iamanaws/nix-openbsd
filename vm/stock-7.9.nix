{ fetchurl }:
let
  fetch =
    file: hash:
    fetchurl {
      url = "https://cdn.openbsd.org/pub/OpenBSD/7.9/amd64/${file}";
      inherit hash;
    };
in
{
  openbsd79-install-iso = fetch "cd79.iso" ((import ../pkgs/openbsd/release.nix).get "7.9")
  .installerHash;
  openbsd79-kernel = fetch "bsd.mp" "sha256-hpNRKB5hay7qjK3njxCBur2I1kbon1es8pOOqlRzR5M=";
}
