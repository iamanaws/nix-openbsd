# Exercise authentication and service login classes in a disposable VM.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  runner = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ./auth.py
      ../guest.py
    ];
  };
  probeValue = "spaces 'quote' $dollar ; semicolon";
  askpass = pkgs.buildPackages.writeShellScript "openbsd-test-askpass" ''
    printf '%s\n' 'VmTest-New9!'
  '';
in
{

  users = {
    groups.service_probe = { };
    users.service_probe = {
      isSystemUser = true;
      group = "service_probe";
      extraGroups = [ "wheel" ];
    };
    classes.service_probe.settings = {
      tc = "daemon";
      openfiles = {
        cur = 64;
        max = 64;
      };
    };
  };
  init.services.service-probe = {
    user = "service_probe";
    startType = "oneshot";
    dependencies = [ "FILESYSTEMS" ];
    before = [ "LOGIN" ];
    directory = "/tmp";
    environment.PROBE = probeValue;
    startCommand = [
      (pkgs.writeShellScript "service-probe" ''
        set -eu
        test "$(id -un)" = service_probe
        test "$(id -gn)" = service_probe
        id -Gn | grep -w wheel
        test "$PROBE" = ${lib.escapeShellArg probeValue}
        test "$PWD" = /tmp
        test "$(ulimit -Sn)" = 64
        test "$(ulimit -Hn)" = 64
        printf 'SERVICE_PROBE_OK\n' > /tmp/service-probe-result
      '')
    ];
  };

  init.services.argument-probe = {
    startType = "foreground";
    startCommand = [
      (lib.getExe' pkgs.coreutils "sleep")
      "300"
    ];
    dependencies = [ "FILESYSTEMS" ];
    before = [ "LOGIN" ];
  };

  system.build.authTest = pkgs.buildPackages.writeShellScriptBin "test-openbsd-auth" ''
    if [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
      echo "The OpenBSD VM tests require KVM" >&2
      exit 1
    fi
    exec ${lib.getExe' pkgs.buildPackages.python3 "python3"} -B ${runner}/nixbsd/auth.py \
      ${lib.getExe' config.system.build.vm "run-${config.system.name}-vm"} \
      ${lib.getExe' pkgs.buildPackages.openssh "ssh"} ${askpass} ${lib.getExe' pkgs.openbsd.id "id"}
  '';
}
