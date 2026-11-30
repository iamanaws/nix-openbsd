{ lib, ... }:
{
  fileSystems."/mnt/manual" = {
    device = "/dev/sd9a";
    fsType = "ffs";
    options = [ "noauto" ];
    noCheck = true;
  };
  networking.interfaces.vether0 = {
    useDHCP = false;
    useSLAAC = false;
    ipv4.addresses = [
      {
        address = "198.18.42.1";
        prefixLength = 24;
      }
    ];
    ipv6.addresses = [
      {
        address = "2001:db8:42::1";
        prefixLength = 64;
      }
    ];
  };
  services = {
    bgpd = {
      enable = true;
      config = ''
        AS 64512
        router-id 198.18.42.1
        listen on 198.18.42.1
      '';
    };
    dhcpd = {
      enable = true;
      interfaces = [ "vether0" ];
      config = "subnet 198.18.42.0 netmask 255.255.255.0 { range 198.18.42.20 198.18.42.30; }";
    };
    ospfd = {
      enable = true;
      config = ''
        router-id 198.18.42.1
        area 0.0.0.0 {
          interface vether0
        }
      '';
    };
    ripd = {
      enable = true;
      config = ''
        interface vether0 {
          passive
        }
      '';
    };
    rad = {
      enable = true;
      config = "interface vether0 { prefix 2001:db8:42::/64 }";
    };
    iked = {
      enable = true;
      config = "set passive";
    };
    ipsec = {
      enable = true;
      config = ''
        flow esp out from 198.18.42.1 to 198.18.42.2 type deny
        flow esp out from 198.18.42.1 to 198.18.42.3 type deny
      '';
    };
    pflogd.enable = true;
    pf.config = lib.mkAfter "block drop quick on vether0 proto udp to port 4242 label \"live-routing\"";
    snmpd.config = lib.mkAfter "# changed";
    relayd.config = lib.mkAfter "# changed";
  };
  networking.dhcpleased.config = lib.mkAfter "# changed";
  security.acme-client = {
    enable = true;
    config = ''
      authority test {
        api url "https://example.invalid/directory"
        account key "/etc/acme/test.key"
      }
      domain example.invalid {
        domain key "/etc/ssl/private/test.key"
        domain full chain certificate "/etc/ssl/test.pem"
        sign with test
      }
    '';
  };
}
