{
  lib,
  python3,
  python3Packages,
  runCommand,
  sqlite-utils,
}:
let
  jinjaPython = python3.withPackages (ps: [ ps.jinja2 ]);
in
{
  jinja2 = runCommand "openbsd-python-jinja2" { } ''
    ${lib.getExe jinjaPython} - <<'PY'
    from jinja2 import Environment
    from markupsafe import Markup, _speedups

    assert _speedups._escape_inner("<&>") == "&lt;&amp;&gt;"
    template = Environment(autoescape=True).from_string("{{ title }}: {{ body }}")
    assert template.render(title="<&>", body=Markup("<b>ok</b>")) == "&lt;&amp;&gt;: <b>ok</b>"
    PY
    touch "$out"
  '';

  sqlite-utils =
    runCommand "openbsd-sqlite-utils-checks"
      {
        nativeBuildInputs = [ sqlite-utils ];
      }
      ''
        export HOME="$TMPDIR/home"
        mkdir -p "$HOME"
        ${lib.getExe python3} ${./sqlite-utils.py}
        touch "$out"
      '';

  cffi-callbacks = python3Packages.cffi.overridePythonAttrs {
    doCheck = true;
    # Legacy ffi.callback() needs writable executable memory, rejected by OpenBSD.
    enabledTestPaths = [ "testing/cffi1/test_recompiler.py" ];
    enabledTests = [ "extern_python" ];
  };
}
