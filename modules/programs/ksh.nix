{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.programs.ksh;
  aliases = lib.filterAttrs (_: value: value != null) cfg.shellAliases;
in
{
  options.programs.ksh = {
    enable = lib.mkEnableOption "system-wide interactive ksh configuration from `/etc/kshrc`";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.openbsd.ksh.override { withSystemRc = true; };
      defaultText = lib.literalExpression "pkgs.openbsd.ksh.override { withSystemRc = true; }";
      description = "The ksh package to use.";
    };

    shellAliases = lib.mkOption {
      type = lib.types.attrsOf (lib.types.nullOr (lib.types.either lib.types.str lib.types.path));
      default = { };
      description = ''
        Aliases for interactive ksh sessions. These override {option}`environment.shellAliases`.
        Set an alias to `null` to omit it in ksh.
      '';
    };

    interactiveShellInit = lib.mkOption {
      type = lib.types.lines;
      default = "";
      description = "Shell code run after {option}`environment.interactiveShellInit` in interactive ksh sessions.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.shells = [ cfg.package ];
    programs.ksh.shellAliases = lib.mapAttrs (_: lib.mkDefault) config.environment.shellAliases;

    environment.etc.kshrc.text = ''
      ${lib.concatMapAttrsStringSep "\n" (
        name: value: "alias -- ${lib.escapeShellArg name}=${lib.escapeShellArg value}"
      ) aliases}

      ${config.environment.interactiveShellInit}
      ${cfg.interactiveShellInit}
    '';
  };
}
