{
  lib,
  replaceVarsWith,
  installShellFiles,
  runtimeShell,
  project,
  nix,
  bash,
  coreutils,
  gnugrep,
  findutils,
  jq,
  less,
}:
let
  switchToConfiguration = replaceVarsWith {
    name = "switch-to-configuration";
    src = ./generation-manager.sh;
    isExecutable = true;
    replacements = {
      inherit runtimeShell;
      live = ./live.sh;
      path = lib.makeBinPath [
        nix
        bash
        coreutils
        gnugrep
        findutils
        jq
        less
      ];
    };
  };
in
replaceVarsWith {
  name = "nixos-rebuild";
  src = ./nixos-rebuild.sh;
  dir = "bin";
  isExecutable = true;
  replacements = {
    inherit runtimeShell;
    systemExpression = "${project}/default.nix";
    path = lib.makeBinPath [
      nix
      coreutils
    ];
  };
  nativeBuildInputs = [ installShellFiles ];
  postInstall = ''
    installManPage ${./nixos-rebuild.8}
  '';
  passthru = { inherit switchToConfiguration; };
  meta.mainProgram = "nixos-rebuild";
}
