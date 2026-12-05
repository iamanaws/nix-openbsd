{
  flakeRef,
  graphFile ? null,
}:
let
  flake = builtins.getFlake flakeRef;
  pkgs = flake.inputs.nixbsd.inputs.nixpkgs.legacyPackages.x86_64-linux;
  inherit (pkgs) lib;
  native = flake.legacyPackages.x86_64-openbsd;
  system = flake.packages.x86_64-openbsd.native-system;
  inventory = import ./cache-roots.nix { inherit flakeRef; };
  name = "openbsd-${flake.nixosConfigurations.openbsd-native.config.openbsd.release}";

  compilerSources = cc: [
    cc.cc.src
    cc.cc.libllvm.src
    cc.bintools.bintools.lld.src
  ];
  # The same source can have different input overrides in two branches of the lock.
  flakeSources =
    parents: input:
    lib.optionals (!(builtins.elem input.outPath parents)) (
      [ input.outPath ]
      ++ lib.concatMap (flakeSources (parents ++ [ input.outPath ])) (
        builtins.attrValues (input.inputs or { })
      )
    );
  sources =
    flakeSources [ ] flake
    ++ [
      native.openbsd.source
      native.nix.src
      native.go.src
      native.go.goBootstrap
      native.go.goBootstrap.src
      native.shfmt.src
      native.shfmt.goModules
    ]
    ++ compilerSources native.stdenv.cc
    ++ compilerSources native.openbsd.sys.stdenv.cc;

  # A tool can occur in several bootstrap stages with different inputs.
  tools = [
    "bmake"
    "clang"
    "cmake-minimal"
    "compiler-rt"
    "libc-openbsd"
    "libcxx"
    "libunwind"
    "lld"
    "llvm"
    "meson"
    "ninja"
  ];
  graph = (builtins.fromJSON (builtins.readFile graphFile)).derivations;
  toolName = drv: (drv.structuredAttrs or drv.env).pname or drv.name;
  nativeTools = lib.filterAttrs (
    _: drv:
    let
      attrs = drv.structuredAttrs or drv.env;
      name = toolName drv;
    in
    drv.system == native.stdenv.buildPlatform.system
    && (
      builtins.elem name tools
      || name == native.stdenv.name
      || lib.hasPrefix "${native.stdenv.name}-" name
      || attrs.src or null == native.nix.src.outPath
    )
  ) graph;
  missing = lib.subtractLists (map toolName (builtins.attrValues nativeTools)) (
    tools ++ [ native.stdenv.name ]
  );
  paths =
    assert lib.assertMsg (missing == [ ]) "Missing native tools: ${lib.concatStringsSep ", " missing}";
    lib.unique (
      map toString sources
      ++ builtins.attrValues (removeAttrs inventory.roots [ "native-system.out" ])
      ++ builtins.attrValues inventory.bootstrap
      ++ lib.concatMap (
        name: map toString (import (builtins.storePath "${builtins.storeDir}/${name}")).all
      ) (builtins.attrNames nativeTools)
    );
  packages = pkgs.linkFarm "${name}-packages" (
    map (path: {
      name = builtins.unsafeDiscardStringContext (builtins.baseNameOf path);
      inherit path;
    }) paths
  );
  members = {
    inherit system packages;
    builder-base = flake.inputs.builderBase.packages.x86_64-linux.native-system;
    installer = flake.packages.x86_64-linux.native-nix-binary-tarball;
  };
in
{
  # Keep revision metadata when the guest opens the flake from its store.
  reference = builtins.flakeRefToString (
    {
      type = "path";
      path = flake.outPath;
    }
    // lib.filterAttrs (
      key: _:
      builtins.elem key [
        "narHash"
        "rev"
        "revCount"
        "lastModified"
      ]
    ) flake.sourceInfo
  );
  manifest = {
    packageRoots = paths;
    members = lib.mapAttrs (_: package: package.outPath) members;
  };
  release = pkgs.linkFarm name members;
}
