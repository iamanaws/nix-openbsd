{
  flakeRef ? toString ../..,
  flake ? builtins.getFlake flakeRef,
}:
let
  pkgs = flake.nixosConfigurations.openbsd-base.pkgs;
  # Fetch the tarball on Linux. Native fetchurl would pull in the later stages.
  inherit (pkgs.buildPackages) hello;
  seed = import (flake.outPath + "/pkgs/openbsd/native-bootstrap.nix") {
    inherit pkgs;
  };
  stdenv = import (flake.outPath + "/pkgs/openbsd/native-stdenv.nix") {
    inherit (flake.legacyPackages.x86_64-openbsd) config;
    nixpkgs = flake.inputs.nixbsd.inputs.nixpkgs.outPath;
    bootstrap = builtins.mapAttrs (
      _: pkg:
      removeAttrs pkg [ "path" ]
      // {
        type = "derivation";
        outPath = pkg.path;
      }
    ) seed;
  };
in
stdenv.mkDerivation {
  pname = "openbsd-seed-hello";
  inherit (hello) src version;
  strictDeps = true;
  preConfigure = ''
    test "$EUID" -ne 0
    unset LD_LIBRARY_PATH
    case ":$PATH:" in
      *:/bin:*|*:/usr/bin:*|*:/usr/local/bin:*) echo "unexpected PATH: $PATH" >&2; exit 1 ;;
    esac
    test "$(command -v "$CC")" = "${stdenv.cc}/bin/clang"
    test "$(command -v "$CXX")" = "${stdenv.cc}/bin/clang++"
    "$CC" --version
    cat > seed.c <<'EOF'
    #include <stdio.h>
    int main(void) { puts("seed C"); }
    EOF
    "$CC" -Wall -Werror seed.c -o seed-c
    ./seed-c | grep -Fx "seed C"

    cat > seed.cc <<'EOF'
    #include <iostream>
    #include <stdexcept>
    int main() {
      try { throw std::runtime_error("seed C++"); }
      catch (const std::exception& e) { std::cout << e.what() << std::endl; }
    }
    EOF
    "$CXX" -Wall -Werror seed.cc -o seed-cxx
    ./seed-cxx | grep -Fx "seed C++"
  '';
  enableParallelBuilding = true;
  doCheck = true;
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    LC_ALL=C "$out/bin/hello" | grep -Fx 'Hello, world!'
    runHook postInstallCheck
  '';
}
