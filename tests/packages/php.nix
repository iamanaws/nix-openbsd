{
  lib,
  fetchFromGitHub,
  php,
  runCommand,
  writeText,
}:
let
  cli = php.unwrapped;
  apcuPhp = php.withExtensions ({ all, ... }: [ all.apcu ]);
  medooPhp = php.withExtensions (
    { all, ... }:
    with all;
    [
      ctype
      filter
      mbstring
      openssl
      pdo_sqlite
    ]
  );
  # Nixpkgs pins the upstream Composer PHAR used to bootstrap its source build.
  composerPhar = medooPhp.packages.composer.composer.src;
  medooVersion = "2.6.1";
  medoo = fetchFromGitHub {
    owner = "catfan";
    repo = "Medoo";
    tag = "v${medooVersion}";
    hash = "sha256-iVLVTzAgtk4efLxZjMsZdeeJcmlaPyCsasasSFiDN+M=";
  };
  composerJson = writeText "composer.json" (
    builtins.toJSON {
      repositories = [
        {
          type = "path";
          url = medoo.outPath;
          options = {
            versions."catfan/medoo" = medooVersion;
            symlink = false;
          };
        }
        { "packagist.org" = false; }
      ];
      require = {
        "catfan/medoo" = medooVersion;
        "ext-pdo_sqlite" = "*";
      };
    }
  );
in
{
  php-core = runCommand "openbsd-php-core" { nativeBuildInputs = [ cli ]; } ''
    tar xf ${cli.src} --strip-components=1
    export TEST_PHP_EXECUTABLE="$(command -v php)" REPORT_EXIT_STATUS=1
    php run-tests.php -q --offline -j"$NIX_BUILD_CORES" tests/basic tests/classes tests/lang
    touch "$out"
  '';

  apcu = runCommand "openbsd-php-apcu" { } ''
    ${lib.getExe apcuPhp} -d apc.enable_cli=1 ${./apcu.php}
    touch "$out"
  '';

  medoo = runCommand "openbsd-composer-medoo" { } ''
    export COMPOSER_HOME="$TMPDIR/composer" COMPOSER_DISABLE_NETWORK=1
    cp ${composerJson} composer.json
    ${lib.getExe medooPhp} ${composerPhar} install --no-interaction
    ${lib.getExe medooPhp} ${./medoo.php}
    touch "$out"
  '';
}
