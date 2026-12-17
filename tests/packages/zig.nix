{
  jq,
  lib,
  ncdu,
  runCommandCC,
  stdenv,
  testers,
  zig,
}:
let
  # Build ncdu with dependencies fetched on this platform, even with a warm binary cache.
  ncduWithNativeDeps = ncdu.override (previous: {
    zig_0_17 = previous.zig_0_17.overrideAttrs (old: {
      passthru = old.passthru // {
        fetchDeps = testers.invalidateFetcherByDrvHash old.passthru.fetchDeps;
      };
    });
  });
in
runCommandCC "openbsd-zig-ncdu"
  {
    nativeBuildInputs = [
      zig
      ncduWithNativeDeps
      jq
    ];
  }
  ''
    export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
    cat > libc.zig <<'EOF'
    const std = @import("std");
    extern "c" fn getpid() c_int;

    test "getpid from libc" {
        try std.testing.expect(getpid() > 0);
    }
    EOF
    zig test -lc libc.zig -femit-bin=libc-test

    ${lib.optionalString (stdenv.hostPlatform.isOpenBSD && stdenv.hostPlatform.isx86_64) ''
      # Exercise indirect calls independently of Zig's self-hosted ELF linker.
      cat > callback.zig <<'EOF'
      extern "c" fn getpid() c_int;
      export fn callback() c_int {
          return getpid();
      }
      EOF
      cat > caller.c <<'EOF'
      #include <unistd.h>
      extern int callback(void);
      int main(void) {
          int (*volatile call)(void) = callback;
          return call() != getpid();
      }
      EOF
      for backend in -fllvm -fno-llvm; do
        zig build-obj "$backend" -lc -fPIC -OReleaseFast callback.zig -femit-bin=callback.o
        "$CC" caller.c callback.o -o caller
        ./caller
      done
    ''}

    ${lib.optionalString stdenv.hostPlatform.isOpenBSD ''
      zig libc > libc.paths
      grep -Fx "crt_dir=$(dirname "$("$CC" -print-file-name=crt0.o)")" libc.paths
      readelf -l libc-test | grep -F 'Requesting program interpreter: ${stdenv.cc.libc}/libexec/ld.so'
      readelf -d libc-test | grep -E 'RPATH|RUNPATH' | grep -F '${stdenv.cc.libc}/lib'

      # Stock OpenBSD has versioned shared libraries alongside static archives.
      mkdir stock-lib
      ln -s ${stdenv.cc.libc}/lib/*.{o,a} ${stdenv.cc.libc}/lib/*.so.* stock-lib/
      sed "s|^crt_dir=.*|crt_dir=$PWD/stock-lib|" libc.paths > stock-libc.paths
      # Keep crtbegin's random-data section live even with linker garbage collection.
      cat >> libc.zig <<'EOF'
      extern var __guard_local: usize;
      test "OpenBSD initializes the stack guard" {
          try std.testing.expect(__guard_local != 0);
      }
      EOF
      for backend in -fllvm ${lib.optionalString stdenv.hostPlatform.isx86_64 "-fno-llvm"}; do
        exe="stock-libc-test$backend"
        zig test "$backend" -lc libc.zig --libc stock-libc.paths -rpath "$PWD/stock-lib" -femit-bin="$exe"
        readelf -n "$exe" | grep -F OpenBSD
        readelf -lW "$exe" | grep -F OPENBSD_RANDOM
        readelf -d "$exe" | grep -E 'NEEDED.*\[libc\.so\.[0-9]+\.[0-9]+\]'
      done

      # Build the probe before simulating a compiler that cannot locate crt0.o.
      cat > fallback.zig <<'EOF'
      const std = @import("std");
      pub fn main(init: std.process.Init) !void {
          const target = try std.zig.system.resolveTargetQuery(init.io, .{});
          var libc = try std.zig.LibCInstallation.findNative(init.gpa, init.io, .{
              .target = &target,
              .environ_map = init.environ_map,
          });
          defer libc.deinit(init.gpa);
          try std.testing.expectEqualStrings("/usr/lib", libc.crt_dir.?);
      }
      EOF
      zig build-exe -lc fallback.zig
      cat > cc-probe <<'EOF'
      #!${stdenv.shell}
      if test "$1" = -print-file-name=crt0.o; then
        echo crt0.o
        exit 0
      fi
      exec "$realCC" "$@"
      EOF
      chmod +x cc-probe
      realCC="$CC" CC="$PWD/cc-probe" ./fallback

      zig test -lc libc.zig --test-no-exec --libc libc.paths \
        -target ${stdenv.hostPlatform.system} --dynamic-linker /usr/libexec/ld.so -femit-bin=explicit-test
      readelf -l explicit-test | grep -F 'Requesting program interpreter: /usr/libexec/ld.so'
    ''}

    mkdir sample
    printf 'OpenBSD' > sample/message
    ncdu -0 -o scan.json sample
    jq -e 'any(.[3][]; .name == "message" and .asize == 7)' scan.json
    touch "$out"
  ''
