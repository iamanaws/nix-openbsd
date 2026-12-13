{
  runCommand,
  python3,
  nix,
  gitMinimal,
  publicKey,
}:
runCommand "nix-openbsd-network-fixtures"
  {
    nativeBuildInputs = [
      (python3.withPackages (p: [ p.cryptography ]))
      nix
      gitMinimal
    ];
  }
  ''
    export NIX_CONFIG='experimental-features = nix-command'
    python3 ${./fixtures.py} "$out"
    test "$(cat "$out/public-key")" = "${publicKey}"
  ''
