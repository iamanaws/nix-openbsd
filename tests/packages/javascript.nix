{
  blade-formatter,
  buildNpmPackage,
  lib,
  pnpmBuildHook,
  runCommand,
  sql-formatter,
  testers,
  tree-sitter-grammars,
  typescript,
  typescript_5,
}:
let
  # Exercise the native fetcher even if another platform has cached the dependencies.
  inherit (testers) invalidateFetcherByDrvHash;
  grammar = tree-sitter-grammars.tree-sitter-json;
  sqlFormatter =
    (sql-formatter.override (previous: {
      fetchPnpmDeps =
        args:
        invalidateFetcherByDrvHash previous.fetchPnpmDeps (
          args
          // {
            fetcherVersion = 5;
            hash = "sha256-dCnosfceXNp8kY8t6yo69/B2FwEXYCKSc+osjtk1dtA=";
          }
        );
    })).overrideAttrs
      (old: {
        # Let pnpmBuildHook supply the build phase for this test.
        buildPhase = null;
        nativeBuildInputs = old.nativeBuildInputs ++ [ pnpmBuildHook ];
      });
  bladeFormatter = blade-formatter.override (previous: {
    fetchYarnDeps = invalidateFetcherByDrvHash previous.fetchYarnDeps;
  });
in
{
  npm =
    buildNpmPackage.override
      (previous: {
        fetchNpmDeps = invalidateFetcherByDrvHash previous.fetchNpmDeps;
      })
      {
        pname = "openbsd-npm-tree-sitter-json";
        inherit (grammar) src version;
        npmDepsFetcherVersion = 2;
        npmDepsHash = "sha256-d0Vi/V45IpVtf4IOb0MpABq3cy1iw0KYt88UBoDtRAo=";
        requiredSystemFeatures = [ "openbsd-wxneeded" ];
        npmFlags = [ "--omit=dev" ];
        npmBuildScript = "install";
        preInstall = ''
          platform=$(node -p 'process.platform + "-" + process.arch')
          install -Dm755 build/Release/tree_sitter_json_binding.node "prebuilds/$platform/tree-sitter-json.node"
        '';
        doInstallCheck = true;
        installCheckPhase = ''
          runHook preInstallCheck
          mkdir consumer
          cd consumer
          ln -s "$out/lib/node_modules" node_modules
          cp ${./tree-sitter-json.ts} check.ts
          for tsc in ${lib.getExe typescript} ${lib.getExe typescript_5}; do
            "$tsc" --version
            "$tsc" --strict --module node16 check.ts
            node check.js
          done
          runHook postInstallCheck
        '';
      };

  pnpm =
    runCommand "openbsd-pnpm-sql-formatter"
      {
        nativeBuildInputs = [ sqlFormatter ];
        requiredSystemFeatures = [ "openbsd-wxneeded" ];
      }
      ''
        printf 'SELECT 1;\n' | sql-formatter > actual
        printf 'SELECT\n  1;\n' > expected
        diff -u expected actual
        touch "$out"
      '';

  yarn =
    runCommand "openbsd-yarn-blade-formatter"
      {
        nativeBuildInputs = [ bladeFormatter ];
        requiredSystemFeatures = [ "openbsd-wxneeded" ];
      }
      ''
        printf '@if(   true )  Hello world!   @endif\n' > input.blade.php
        blade-formatter input.blade.php > actual
        printf '@if (true)\n    Hello world!\n@endif\n' > expected
        diff -u expected actual
        touch "$out"
      '';
}
