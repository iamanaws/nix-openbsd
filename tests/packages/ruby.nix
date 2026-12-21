{
  lib,
  runCommand,
  runCommandCC,
  bundler,
  ruby,
}:
let
  inherit (ruby.gems) redcarpet;
in
{
  ruby-bootstrap = runCommand "openbsd-ruby-bootstrap" { nativeBuildInputs = [ ruby ]; } ''
    tar xf ${ruby.src} --strip-components=1
    test -e bootstraptest/test_literal.rb
    ruby bootstraptest/runner.rb --ruby="$(command -v ruby)" -j"$NIX_BUILD_CORES"
    touch "$out"
  '';

  redcarpet =
    runCommandCC "openbsd-bundler-redcarpet"
      {
        nativeBuildInputs = [
          bundler
          ruby
        ];
      }
      ''
        export HOME="$TMPDIR/home" BUNDLE_PATH="$PWD/bundle"
        mkdir -p "$HOME" vendor/cache
        cp ${redcarpet.src} vendor/cache/redcarpet-${redcarpet.version}.gem
        cat > Gemfile <<'GEMFILE'
        source "https://rubygems.org"
        gem "redcarpet", "=${redcarpet.version}"
        GEMFILE
        cat > render.rb <<'RUBY'
        require "redcarpet"
        markdown = Redcarpet::Markdown.new(Redcarpet::Render::HTML)
        abort unless markdown.render("**OpenBSD**").strip == "<p><strong>OpenBSD</strong></p>"
        RUBY
        ${lib.getExe (ruby.withPackages (gems: [ gems.redcarpet ]))} render.rb
        bundle install --local
        bundle exec ruby render.rb
        touch "$out"
      '';
}
