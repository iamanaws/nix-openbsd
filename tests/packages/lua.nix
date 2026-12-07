{
  lib,
  fetchurl,
  runCommand,
  runCommandCC,
  lua5_4,
}:
let
  suite = fetchurl {
    url = "https://www.lua.org/tests/lua-${lua5_4.version}-tests.tar.gz";
    hash = "sha256-fZcYRfVF/8CfuzEoqGssZSQWHHDQ/fAVShbowAw0P8o=";
  };
  inherit (lua5_4.pkgs) luafilesystem luarocks;
in
{
  lua = runCommand "openbsd-lua-tests" { nativeBuildInputs = [ lua5_4 ]; } ''
    tar -xzf ${suite}
    cd lua-${lua5_4.version}-tests
    # OpenBSD accepts Portuguese locale names but keeps the decimal point.
    substituteInPlace literals.lua --replace-fail \
      'if os.setlocale("pt_BR") or os.setlocale("ptb") then' \
      'if (os.setlocale("pt_BR") or os.setlocale("ptb")) and string.format("%.1f", 1.5) == "1,5" then'
    set -o pipefail
    lua -e "_port=true" all.lua | tee suite.log
    grep -Fxq 'final OK !!!' suite.log
    printf 'print(6 * 7)\n' | luac -o answer.luac -
    test "$(lua answer.luac)" = 42
    touch "$out"
  '';

  luarocks =
    runCommandCC "openbsd-luarocks-tests"
      {
        nativeBuildInputs = [
          lua5_4
          luarocks
        ];
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME" "$TMPDIR/rocks"
        cp -R ${luafilesystem.src} source
        chmod -R u+w source
        cd source
        rockspec="$(stripHash ${luafilesystem.knownRockspec})"
        cp ${luafilesystem.knownRockspec} "$rockspec"
        luarocks --tree="$TMPDIR/tree" --only-server="$TMPDIR/rocks" make "$rockspec"
        LUA_CPATH="$TMPDIR/tree/lib/lua/${lua5_4.luaversion}/?.so" lua tests/test.lua
        ${lib.getExe (lua5_4.withPackages (ps: [ ps.penlight ]))} \
          -e 'assert(require("pl.path").isfile("tests/test.lua"))'
        touch "$out"
      '';
}
