{
  pkgs,
  flake,
  formatter,
  pythonTarget,
}:
let
  inherit (pkgs) lib;
  python = pkgs.python3.withPackages (ps: [
    ps.cffi
    ps.cryptography
    ps.pexpect
    ps.setuptools
  ]);
  source = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.fileFilter (
      file: file.hasExt "nix" || file.hasExt "py" || file.hasExt "sh"
    ) ../.;
  };
  check =
    name: nativeBuildInputs: script:
    pkgs.runCommand "openbsd-${name}" { inherit nativeBuildInputs; } ''
      export HOME="$TMPDIR"
      cp -r ${source} src
      chmod -R u+w src
      cd src
      ${script}
      touch "$out"
    '';
in
{
  local = import ./local.nix { inherit pkgs flake; };
  format = check "format" [ formatter ] "treefmt --ci --walk filesystem";
  lint =
    check "lint"
      [
        pkgs.deadnix
        pkgs.statix
        pkgs.ruff
        pkgs.pyright
        pkgs.shellcheck
        python
      ]
      ''
        deadnix --fail
        statix check .
        ruff check --no-cache --target-version ${pythonTarget} --extend-select UP
        echo '{"reportDeprecated":"error"}' > pyrightconfig.json
        pyright --pythonpath ${lib.getExe' python "python"}

        # Resolve the templated interpreter and imports in the lint copy.
        rebuild=pkgs/openbsd/nixos-rebuild
        substituteInPlace "$rebuild/"{generation-manager,nixos-rebuild}.sh \
          --replace-fail '@runtimeShell@' '${pkgs.runtimeShell}'
        substituteInPlace "$rebuild/generation-manager.sh" \
          --replace-fail '@live@' './live.sh' \
          --replace-fail '@runtimeState@' './runtime-state.sh'

        shopt -s globstar dotglob
        for script in **/*.sh; do
          # ShellCheck follows these helpers from the scripts that source them.
          case "$script" in
            "$rebuild/live.sh"|"$rebuild/runtime-state.sh") continue ;;
            tests/assertions.sh|tests/network/lib.sh|tests/network/autoconf.sh) continue ;;
            tests/generations/cron-check.sh|tests/generations/live-check.sh|\
            tests/generations/ntpd-check.sh|tests/generations/ssh-check.sh) continue ;;
            installer/install.sh) shell=ksh ;;
            *) shell=bash ;;
          esac
          if [[ $(head -n1 "$script") == '#!'* ]]; then
            shellcheck -ax -P SCRIPTDIR "$script"
          else
            shellcheck -ax -P SCRIPTDIR -s "$shell" "$script"
          fi
        done
      '';
}
