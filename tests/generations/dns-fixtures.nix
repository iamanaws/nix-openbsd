{ pkgs, lib, ... }:
let
  # libunbound answers .test locally; use a domain served by our test forwarder.
  settings = name: {
    services.resolvd.config = lib.mkForce ''
      search ${name}.dns.example.com
      nameserver 10.0.2.3
      lookup bind file
    '';
    services.unwind.config = ''
      forwarder { 127.0.0.1 port 15353 }
      preference { forwarder }
      force accept bogus forwarder { dns.example.com }
      block list "${pkgs.writeText "dns-blocklist-${name}" "blocked-${name}.dns.example.com\n"}"
    '';
  };
  b = settings "b";
  failedStart = service: [
    b
    {
      services.${service}.extraFlags = [ "-v" ];
      init.services.${service}.preStart = lib.mkAfter "false";
    }
  ];
in
{
  common = {
    services.ntpd.config = lib.mkForce "server 127.0.0.2\n";
    services.unwind.enable = true;
    # Fail once for recovery; preserve unwind's usual SIGHUP reload below.
    openbsd.rc.services = lib.genAttrs [ "resolvd" "unwind" ] (name: {
      hooks.rc_reload = lib.mkBefore ''
        if [ -f /run/dns-fail-${name}-reload ]; then
          rm /run/dns-fail-${name}-reload
          return 1
        fi
        ${lib.optionalString (name == "unwind") "_rc_sendsig HUP"}
      '';
    });
  };
  a = settings "a";
  inherit b;
  variants = {
    invalid = [
      b
      { services.unwind.config = lib.mkForce "this is not an unwind configuration"; }
    ];
    failed-resolvd-start = failedStart "resolvd";
    failed-unwind-start = failedStart "unwind";
  };
}
