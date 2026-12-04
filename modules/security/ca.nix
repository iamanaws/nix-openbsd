{
  config,
  lib,
  pkgs,
  ...
}:
{
  environment.etc."ssl/cert.pem" = lib.mkIf (
    pkgs.stdenv.hostPlatform.isOpenBSD && config.security.pki.installCACerts
  ) { source = config.security.pki.caBundle; };
}
