# Test openbsd-base's Nix package and daemon with a guest smoke test and archive fixtures.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  compiler = import ./compiler.nix { inherit pkgs; };
  ptyFixtures = pkgs.callPackage ./pty-fixtures.nix { };
  # fixtures.py derives this public test key deterministically. Keep evaluation build-free.
  publicKey = "nix-openbsd-test:7/tLjD5jR6jY+iuhVPo8GVoK/DrX2q+f477Dx/i329E=";
  networkFixtures = pkgs.buildPackages.callPackage ./fixtures.nix { inherit publicKey; };
  archives =
    pkgs.buildPackages.runCommand "nix-openbsd-test-archives"
      {
        nativeBuildInputs = with pkgs.buildPackages; [
          gnutar
          gzip
          bzip2
          xz
        ];
      }
      ''
        mkdir -p "$out" fixture
        echo 42 > fixture/default.nix
        tar -czf "$out/fixture.tar.gz" fixture
        tar -cjf "$out/fixture.tar.bz2" fixture
        tar -cJf "$out/fixture.tar.xz" fixture
      '';
in
{
  security.pki.certificateFiles = [ "${networkFixtures}/cert.pem" ];
  nix.settings.trusted-public-keys = [ publicKey ];
  nix.settings.trusted-substituters = [ "https://10.0.2.2:18443/cache" ];

  environment = {
    # OpenBSD's temporary boot rules block the host's HTTPS fixture.
    etc."pf.os".text = "";
    etc."pf.conf".text = ''
      block all
      pass on lo0
      pass out inet proto udp from any port bootpc to any port bootps
      pass in inet proto udp from any port bootps to any port bootpc
      pass out inet proto tcp to 10.0.2.2 port 18443
    '';
    systemPackages = [
      (pkgs.writeShellScriptBin "smoke-test-nix-openbsd" (
        ''
          export NIX_OPENBSD_TEST_VERSION=${config.nix.package.version}
          export NIX_OPENBSD_TEST_RELEASE=${pkgs.openbsd.version}
          export NIX_OPENBSD_TEST_SHELL=${pkgs.runtimeShell}
          export NIX_OPENBSD_TEST_ARCHIVES=${archives}
          export NIX_OPENBSD_TEST_NETWORK=${networkFixtures}
          export NIX_OPENBSD_TEST_SLEEP=${lib.getExe' pkgs.coreutils "sleep"}
          export NIX_OPENBSD_TEST_IFCONFIG=${lib.getExe' pkgs.openbsd.ifconfig "ifconfig"}
          export NIX_OPENBSD_TEST_COMPILER=${lib.getExe' compiler "tcc"}
          export NIX_OPENBSD_TEST_LIBC=${lib.getLib pkgs.stdenv.cc.libc}
          export NIX_OPENBSD_TEST_COREUTILS=${pkgs.coreutils}/bin
          export NIX_OPENBSD_TEST_NATIVE=${./native-build.nix}
          export NIX_OPENBSD_TEST_PTY_FIXTURES=${ptyFixtures}
          export NIX_OPENBSD_TEST_PTY=${./pty.sh}
        ''
        + builtins.readFile ./guest.sh
      ))
    ];
  };

  system.build.nixTestServer = pkgs.buildPackages.writeShellScriptBin "serve-nix-openbsd-fixtures" ''
    exec ${lib.getExe' pkgs.buildPackages.python3 "python3"} ${./serve.py} ${networkFixtures} "$@"
  '';
  virtualisation.vmVariant.virtualisation.memorySize = 2048;
}
