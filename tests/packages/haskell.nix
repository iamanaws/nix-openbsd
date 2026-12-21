{
  cabal-install,
  ghc,
  haskellPackages,
  runCommandCC,
}:
runCommandCC "openbsd-haskell-cabal"
  {
    nativeBuildInputs = [
      ghc
      cabal-install
      haskellPackages.happy
    ];
  }
  ''
    export HOME="$TMPDIR/home" CABAL_DIR="$TMPDIR/cabal"
    mkdir -p "$HOME" "$CABAL_DIR" src app
    echo 'active-repositories: :none' > "$CABAL_DIR/config"

    cat > grammar.y <<'EOF'
    {
    module Parser (count) where
    }
    %name count
    %tokentype { Char }
    %error { parseError }
    %token x { 'x' }
    %%
    Count :: { Int }
      : x       { 1 }
      | Count x { $1 + 1 }
    {
    parseError _ = error "invalid input"
    }
    EOF
    happy --ghc -o src/Parser.hs grammar.y
    cat > app/Main.hs <<'EOF'
    {-# LANGUAGE ForeignFunctionInterface #-}
    import Control.Exception (bracket)
    import Foreign.C.Types
    import Foreign.Ptr
    import Parser (count)
    type Callback = CInt -> IO CInt
    foreign import ccall "wrapper" wrap :: Callback -> IO (FunPtr Callback)
    foreign import ccall "call_count" callCount :: FunPtr Callback -> IO CInt
    main = do
      let parse n = pure . fromIntegral . count $ replicate (fromIntegral n) 'x'
      result <- bracket (wrap parse) freeHaskellFunPtr callCount
      if result == 3 then putStrLn "parsed" else fail "wrong count"
    EOF
    cat > app/callback.c <<'EOF'
    int call_count(int (*f)(int)) { return f(3); }
    EOF
    cat > parser-check.cabal <<'EOF'
    cabal-version: 3.0
    name: parser-check
    version: 0.1.0.0
    common client
      hs-source-dirs: app
      c-sources: app/callback.c
      default-language: Haskell2010
      build-depends: base, parser-check
    library
      hs-source-dirs: src
      default-language: Haskell2010
      exposed-modules: Parser
      build-depends: base, array
    executable parser-check
      import: client
      main-is: Main.hs
    test-suite parse
      import: client
      type: exitcode-stdio-1.0
      main-is: Main.hs
    EOF
    cabal build --offline exe:parser-check
    cabal test --offline test:parse
    "$(cabal list-bin exe:parser-check)" | grep -Fx parsed

    # The installed executable must find its shared library outside the build tree.
    cabal act-as-setup -- configure --prefix="$TMPDIR/installed" --enable-shared --enable-executable-dynamic
    cabal act-as-setup -- build
    cabal act-as-setup -- copy
    readelf -d "$TMPDIR/installed/bin/parser-check" | grep -E 'NEEDED.*libHSparser-check'
    mv dist previous-dist
    unset LD_LIBRARY_PATH
    "$TMPDIR/installed/bin/parser-check" | grep -Fx parsed
    touch "$out"
  ''
