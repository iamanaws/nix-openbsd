{
  cargo,
  ripgrep,
  runCommandCC,
  rustc,
}:
runCommandCC "openbsd-cargo-offline"
  {
    nativeBuildInputs = [
      cargo
      rustc
      ripgrep
    ];
  }
  ''
    export CARGO_HOME="$TMPDIR/cargo" CARGO_NET_OFFLINE=true
    cargo new --vcs none --lib example
    cd example
    cargo generate-lockfile
    cargo test --frozen
    cargo doc --frozen --no-deps
    test -s target/doc/example/index.html
    cargo rustc --frozen --lib -- --emit=llvm-ir
    grep -q cf-protection-branch target/debug/deps/*.ll
    rg --files src | grep -Fx src/lib.rs
    printf 'OpenBSD\n' | rg -P '^Open(?=BSD)BSD$'
    touch "$out"
  ''
