{ callPackage }:
{
  inherit (callPackage ./python.nix { }) cffi-callbacks sqlite-utils;

  packages = callPackage ./consumer.nix { };
  libevent = callPackage ./libevent.nix { };
}
