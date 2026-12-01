{
  lib,
  replaceVarsWith,
  installShellFiles,
  runtimeShell,
  stdenvNoCC,
  project,
  nix,
  bash,
  coreutils,
  openssh,
  openbsd,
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
      runtimeState = ./runtime-state.sh;
      path = lib.makeBinPath [
        nix
        bash
        coreutils
        gnugrep
        findutils
        openbsd.hostname
        openbsd.ifconfig
        openbsd.route
        openbsd.sysctl
        openbsd.pfctl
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
    hostSystem = stdenvNoCC.hostPlatform.system;
    installerExpression = "${project}/installer";
    systemExpression = "${project}/default.nix";
    path = lib.makeBinPath [
      nix
      coreutils
      openssh
      jq
    ];
  };
  nativeBuildInputs = [ installShellFiles ];
  postInstall = ''
    installManPage ${./nixos-rebuild.8}
  '';
  passthru = { inherit switchToConfiguration; };
  meta.mainProgram = "nixos-rebuild";
}
