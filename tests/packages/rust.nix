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
    cargo new --vcs none --lib process-id
    cat > process-id/src/lib.rs <<'RS'
    unsafe extern "C" {
        fn getpid() -> i32;
    }

    pub fn pid() -> u32 {
        unsafe { getpid() as u32 }
    }
    RS
    cd example
    cargo add --path ../process-id
    mkdir tests
    cat > tests/pid.rs <<'RS'
    #[test]
    fn same_process() {
        assert_eq!(process_id::pid(), std::process::id());
    }
    RS
    cargo generate-lockfile
    cargo test --frozen
    cargo doc --frozen --no-deps
    test -s target/doc/example/index.html
    cargo rustc --frozen --lib -- --emit=llvm-ir="$PWD/example.ll"
    grep -Fq '"cf-protection-branch", i32 1}' example.ll
    rg --files src | grep -Fx src/lib.rs
    printf 'OpenBSD\n' | rg -P '^Open(?=BSD)BSD$'
    touch "$out"
  ''
