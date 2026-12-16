{ pkgs, source }:
pkgs.writeShellApplication {
  name = "test-openbsd";
  runtimeEnv.OPENBSD_TEST_SUITES = (import ./suites.nix).manifestFile pkgs;
  runtimeInputs = with pkgs; [
    python3
    nix.nix-cli
    bash
    coreutils
    findutils
    gnugrep
    gnused
    gawk
    jq
  ];
  text = ''
    exec python3 -B ${source}/tests/run.py \
      --host-system ${pkgs.stdenv.hostPlatform.system} "$@"
  '';
}
