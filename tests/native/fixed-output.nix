# A fresh name forces the remote daemon to hash and register the output.
builtins.derivation {
  name = "openbsd-fixed-output-${toString builtins.currentTime}";
  system = "x86_64-openbsd";
  builder = "/bin/sh";
  args = [
    "-ec"
    ''echo hello > "$out"''
  ];
  outputHashAlgo = "sha256";
  outputHashMode = "flat";
  outputHash = builtins.hashString "sha256" "hello\n";
}
