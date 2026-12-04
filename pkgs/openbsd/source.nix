{
  callPackage,
  path,
  fetchFromGitHub,
  openbsdRelease ? (import ./release.nix).default,
}:
let
  release = (import ./release.nix).get openbsdRelease;
in
{
  inherit (release) version;
  source =
    if openbsdRelease == "current" then
      fetchFromGitHub {
        owner = "openbsd";
        repo = "src";
        inherit (release) rev;
        hash = release.sourceHash;
      }
    else
      (callPackage (path + "/pkgs/os-specific/bsd/openbsd/pkgs/source.nix") {
        inherit (release) version;
      }).overrideAttrs
        { outputHash = release.sourceHash; };
}
