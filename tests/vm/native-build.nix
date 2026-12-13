{ flakeRef, nonce }:
let
  flake = builtins.getFlake flakeRef;
  pkgs = flake.legacyPackages.x86_64-openbsd;
in
# Force a fresh build while preserving Hello's package metadata and checks.
pkgs.hello.overrideAttrs (old: {
  env = (old.env or { }) // {
    OPENBSD_TEST_NONCE = nonce;
  };
  allowSubstitutes = false;
  preferLocalBuild = true;
  preBuild = (old.preBuild or "") + ''
    test "$(uname -s)" = OpenBSD
    test "$EUID" -ne 0
  '';
  postInstall = (old.postInstall or "") + ''
    printf '%s\n' "$EUID" > "$out/build-uid"
    printf '%s\n' "$OPENBSD_TEST_NONCE" > "$out/build-nonce"
  '';
})
