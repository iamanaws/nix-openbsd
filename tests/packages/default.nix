{ callPackage }:
{
  inherit (callPackage ./go.nix { }) sql-migrate;
  inherit (callPackage ./javascript.nix { }) npm pnpm yarn;
  inherit (callPackage ./lua.nix { }) lua luarocks;
  inherit (callPackage ./perl.nix { }) dbd-sqlite;
  inherit (callPackage ./php.nix { }) apcu medoo php-core;
  inherit (callPackage ./python.nix { }) cffi-callbacks jinja2 sqlite-utils;
  inherit (callPackage ./ruby.nix { }) redcarpet ruby-bootstrap;

  cargo = callPackage ./rust.nix { };
  haskell = callPackage ./haskell.nix { };
  nodejs = callPackage ./nodejs.nix { };
  packages = callPackage ./consumer.nix { };
  interop = callPackage ./interop.nix { };
  libevent = callPackage ./libevent.nix { };
  zig = callPackage ./zig.nix { };
}
