{ pkgs }:
let
  templates = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [
      ./build-dir-cleanup.cc
      ./file-flags.cc
      ./helper-policies.cc
      ./kill-user.cc
    ];
  };
in
pkgs.runCommandCC "openbsd-isolation-helpers"
  {
    nativeBuildInputs = [
      pkgs.patch
      pkgs.python3
    ];
  }
  ''
    mkdir -p unix/build "$out/bin"
    cp ${pkgs.nix.src}/src/libstore/unix/build/unix-derivation-builder{.cc,-impl.hh} unix/build/
    cp ${pkgs.nix.src}/src/libutil/unix/{processes,file-descriptor}.cc unix/
    patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/port/nix-openbsd-builder-pty.patch}
    patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/hardening/nix-openbsd-builder-helpers.patch}
    patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/hardening/nix-openbsd-kill-user.patch}
    patch -p1 --fuzz=0 < ${../../pkgs/openbsd/nix/port/nix-openbsd-closefrom.patch}
    python3 -B ${./prepare-helpers.py} ${templates} ${../../pkgs/openbsd/nix/sandbox/nix-openbsd-sandbox.patch}

    flags=(-std=c++23 -Wall -Wextra -Werror)
    "$CXX" "''${flags[@]}" -I. helper-policies.cc sysv-ipc.cc -o "$out/bin/helper-policies"
    for name in build-dir-cleanup file-flags kill-user; do
      "$CXX" "''${flags[@]}" "$name.cc" -o "$out/bin/$name"
    done
  ''
