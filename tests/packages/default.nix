{ callPackage }:
{
  inherit (callPackage ./go.nix { }) sql-migrate;
  inherit (callPackage ./lua.nix { }) lua luarocks;
  inherit (callPackage ./perl.nix { }) dbd-sqlite;
  inherit (callPackage ./python.nix { }) cffi-callbacks jinja2 sqlite-utils;

  packages = callPackage ./consumer.nix { };
  libevent = callPackage ./libevent.nix { };
}
