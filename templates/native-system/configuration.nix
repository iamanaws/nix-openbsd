{ pkgs, ... }:
{
  networking.hostName = "my-openbsd";
  # Use a keyboard and display instead of the reference VM's serial console.
  # boot.loader.stand-openbsd.console = pkgs.lib.mkForce "pc0";
  # For a new image, choose a DUID and use it for both filesystems.
  # fileSystems."/".device = pkgs.lib.mkForce "0123456789abcdef.a";
  # fileSystems."/boot/efi".device = pkgs.lib.mkForce "0123456789abcdef.i";
  environment.systemPackages = with pkgs; [
    hello
    jq
    openbsd.hexdump
    openbsd.kbd
    openbsd.whereis
  ];

  services.resolvd.enable = true;

  # Provision this file before activation, or configure a wheel user with an SSH key.
  users.users.root.hashedPasswordFile = "/var/db/root.hash";
}
