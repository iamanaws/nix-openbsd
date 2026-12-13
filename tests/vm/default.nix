{ pkgs, source }:
pkgs.writeShellApplication {
  name = "test-openbsd-native-vm";
  runtimeInputs = with pkgs; [
    python3
    nix.nix-cli
  ];
  text = ''
    exec python3 -B ${source}/tests/vm/run.py ${source} "$@"
  '';
}
