{
  flakeRef,
  system ? builtins.currentSystem,
  suites ? "",
  selection ? "{}",
  expected ? "{}",
  cores ? 8,
  memorySize ? 16384,
}:
let
  flake = builtins.getFlake flakeRef;
  inherit (flake.inputs) nixbsd;
  inherit (nixbsd.inputs.nixpkgs) lib;
  host = nixbsd.inputs.nixpkgs.legacyPackages.${system};
  pkgs = flake.legacyPackages.x86_64-openbsd;
  # Apply the same selection before evaluating inputs on the host and in the guest.
  options = builtins.fromJSON selection;
  names = options.packages or [ ];
  checks = flake.checks.x86_64-openbsd;
  selectedChecks =
    if names == [ ] then
      checks
    else
      lib.genAttrs names (
        name:
        checks.${name}
          or (throw "Unknown OpenBSD package check '${name}'. Choose from: ${lib.concatStringsSep ", " (builtins.attrNames checks)}")
      );
  firmwarePath = builtins.unsafeDiscardStringContext flake.nixosConfigurations.openbsd-webserver.pkgs.buildPackages.OVMF.fd.outPath;
  catalogue = import ./suites.nix;
  nativeTargets = {
    base = flake.packages.x86_64-openbsd.native-system;
    dhcpleased = pkgs.openbsd.dhcpleased;
    go-bootstrap = pkgs.go.goBootstrap;
    go-toolchain = pkgs.go;
    inherit (pkgs) shfmt;
    maintenance-scripts = pkgs.openbsd.maintenance-scripts;
  }
  // catalogue.targets {
    inherit flake pkgs selectedChecks;
    workflowsOnly = options.workflowsOnly or false;
  };
  suiteNames = lib.splitString " " suites;
  selected = builtins.filter (suite: builtins.elem suite.name suiteNames) catalogue.manifest;
  fixtures = lib.unique (lib.concatMap (suite: suite.fixtures) selected);
  # Recovery runs GC before evaluating the template. Retain the builder
  # baseline and its own pinned NixBSD and Nixpkgs inputs too.
  inputSources =
    input: [ input.outPath ] ++ lib.concatMap inputSources (builtins.attrValues (input.inputs or { }));
in
{
  inherit nativeTargets;
  vmPaths = {
    sources = [
      flake.outPath
      nixbsd.outPath
    ];
    system = nativeTargets.base.outPath;
    sqliteUtils = flake.packages.x86_64-openbsd.sqlite-utils.outPath;
  };
  offlineRoots = lib.unique (inputSources flake);
  nativePaths = lib.genAttrs fixtures (name: nativeTargets.${name}.outPath);
  # Evaluate the requested fixtures together. Refuse host/guest drift before building.
  nativeInputs = lib.mapAttrsToList (
    name: path:
    let
      target = nativeTargets.${name};
    in
    if target.outPath == path then
      target
    else
      throw "OpenBSD fixture ${name}: expected ${path}, got ${target.outPath}"
  ) (builtins.fromJSON expected);
  qemu = if host.stdenv.hostPlatform.isx86_64 then host.qemu_kvm else host.qemu;
  native =
    (import ./native {
      inherit nixbsd cores memorySize;
      project = flake.outPath;
    }).test;
  # Boot a private copy of a prepared disk without assembling another image.
  preparedLauncher = import ../vm/launcher.nix {
    pkgs = host;
    firmware = builtins.appendContext firmwarePath { "${firmwarePath}".path = true; };
  };
  rawLauncher = import ../vm/launcher.nix {
    pkgs = host;
    image = flake.packages.${system}.native-raw-image;
    firmware = builtins.appendContext firmwarePath { "${firmwarePath}".path = true; };
  };
}
