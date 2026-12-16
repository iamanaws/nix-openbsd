{ pkgs, lib, ... }:
let
  rule = name: {
    security.doas.extraRules = [
      {
        users = [ "bestie" ];
        runAs = "root";
        cmd = pkgs.lib.getExe' pkgs.coreutils "echo";
        args = [ name ];
        noPass = true;
      }
    ];
  };
  a = rule "a";
  b = rule "b";
in
{
  common = {
    security.sudo.enable = false;
    users.users.doas-test.isNormalUser = true;
    security.doas.extraRules = [
      {
        users = [ "bestie" ];
        runAs = "daemon";
        cmd = pkgs.lib.getExe' pkgs.coreutils "id";
        args = [ "-u" ];
        noPass = true;
      }
      {
        users = [ "bestie" ];
        runAs = "daemon";
        cmd = pkgs.lib.getExe' pkgs.coreutils "env";
        args = [ ];
        noPass = true;
      }
    ];
  };
  inherit a b;
  # doas matches command paths literally, before resolving binary symlinks.
  tools = { inherit (pkgs) coreutils; };
  variants = {
    nopass-wheel = [
      a
      { security.doas.wheelNeedsPassword = false; }
    ];
    without-doas = [
      { security.doas.enable = lib.mkForce false; }
    ];
    invalid = [
      b
      {
        # Bypass the build-time check to exercise validation before activation.
        environment.etc."doas.conf".source = lib.mkForce (
          pkgs.writeText "invalid-doas.conf" "permit nopass\n"
        );
      }
    ];
  };
}
