{ lib, ... }:
let
  settings = name: recipient: {
    services.smtpd.aliases = ''
      root: ${recipient}
      postmaster: root
      MAILER-DAEMON: postmaster
      cron-report: root
    '';
    services.cron.systemCronJobs = [
      "MAILTO=cron-report"
      "* * * * * daemon echo mail-cron-${name}"
    ];
  };
  b = settings "b" "mail-test";
in
{
  common.users.users.mail-test.isNormalUser = true;
  a = settings "a" "bestie";
  inherit b;
  variants = {
    invalid = [
      b
      { services.smtpd.config = lib.mkForce "not an smtpd configuration\n"; }
    ];
    failed-start = [
      b
      { init.services.smtpd.preStart = lib.mkAfter "false"; }
    ];
    without-mail = [ { services.smtpd.enable = lib.mkForce false; } ];
  };
}
