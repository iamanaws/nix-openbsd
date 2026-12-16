{ config, lib, ... }:
let
  settings = name: count: {
    services.syslogd.config = lib.mkAfter ''
      local0.notice /var/log/logging-${name}
    '';
    services.newsyslog = {
      config = lib.mkForce "/var/log/logging-${name} root:wheel 640 ${toString count} 1 *\n";
      createLogFiles = config.services.newsyslog.createLogFiles ++ [ "/var/log/logging-${name}" ];
    };
  };
  a = settings "a" 1;
  b = settings "b" 2;
in
{
  inherit a b;
  variants = {
    rotation = [
      (settings "a" 2)
      { services.newsyslog.createLogFiles = [ "/var/log/logging-new" ]; }
    ];
    without-rotation = [
      a
      { services.newsyslog.enable = lib.mkForce false; }
    ];
    invalid = [
      b
      { services.newsyslog.config = lib.mkForce "this is not a newsyslog configuration\n"; }
    ];
    failed-start = [
      b
      { init.services.syslogd.preStart = lib.mkAfter "false"; }
    ];
  };
}
