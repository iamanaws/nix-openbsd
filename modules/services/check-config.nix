# Run the daemon's configuration test against the candidate generation.
{ lib }:
{
  command,
  file,
  private ? false,
}:
let
  argument =
    arg:
    if arg == "/etc/${file}" then
      (if private then ''"$copy"'' else ''"$target/etc/${file}"'')
    else
      lib.escapeShellArg arg;
in
lib.optionalString (builtins.elem "/etc/${file}" command) (
  # Some OpenBSD parsers require a root-only file.
  lib.optionalString private ''
    copy=$(mktemp)
    trap 'rm -f "$copy"' EXIT
    cat "$target/etc/${file}" > "$copy"
  ''
  + lib.concatMapStringsSep " " argument (
    [
      (builtins.head command)
      "-n"
    ]
    ++ builtins.tail command
  )
)
