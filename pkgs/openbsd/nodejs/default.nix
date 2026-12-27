{
  nodejs-slim_24,
  fetchFromGitHub,
  fetchpatch,
  lib,
  bzip2,
  python3,
  openbsd,
  flock,
  gnumake,
  libuv,
}:
let
  # Node's configure script imports bz2.
  python =
    (python3.override {
      self = python;
      __splices.pythonOnBuildForHost = python;
    }).overrideAttrs
      (old: {
        buildInputs = old.buildInputs ++ [ bzip2 ];
        allowedReferences = old.allowedReferences ++ [ (lib.getLib bzip2) ];
      });
  # OpenBSD ports at the update to the same Node.js release.
  ports = fetchFromGitHub {
    owner = "openbsd";
    repo = "ports";
    rev = "37002f34f1c702f434b6c635c6c41f713abc379c";
    rootDir = "lang/node/patches";
    hash = "sha256-m89GuYabOXwUnDTQ/mvo+i+mSk3e8kXc3ooNsE2Zryg=";
  };
in
lib.addMetaAttrs { platforms = nodejs-slim_24.meta.platforms ++ [ "x86_64-openbsd" ]; } (
  (nodejs-slim_24.override {
    python3 = python;
    libuv = libuv.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        ./libuv-enodata.patch
        ./libuv-ipv6-scope.patch
      ];
    });
  }).overrideAttrs
    (old: {
      requiredSystemFeatures = (old.requiredSystemFeatures or [ ]) ++ [ "openbsd-wxneeded" ];
      patches = old.patches ++ [
        ./ada-include.patch
        ./execve-empty-argv.patch
        ./wildcard-listen.patch
        ./wasm-stacks.patch
        ./test-network.patch
        ./test-platform.patch
        ./test-watch.patch
        (fetchpatch {
          name = "v8-use-standard-hash.patch";
          url = "https://github.com/v8/v8/commit/65ce14d8731e929584344a0d65d6efd2296fa797.patch";
          stripLen = 1;
          extraPrefix = "deps/v8/";
          # Node 24's profiler still uses integer keys.
          excludes = [ "deps/v8/src/profiler/profile-generator.h" ];
          hash = "sha256-M7xBnYxSY+r/xbjQYSvI+4MHOQJNswp9W2FamAaWABw=";
        })
      ];
      buildInputs = old.buildInputs ++ [ openbsd.libexecinfo ];
      nativeBuildInputs = old.nativeBuildInputs ++ [ flock ];
      postPatch = (old.postPatch or "") + ''
        # V8 relies on transitive includes removed in libc++ 23.
        substituteInPlace deps/v8/src/base/strings.h \
          --replace-fail '#define V8_BASE_STRINGS_H_' $'#define V8_BASE_STRINGS_H_\n\n#include <stdarg.h>'
        substituteInPlace deps/v8/src/wasm/pgo.h \
          --replace-fail '#include <vector>' $'#include <atomic>\n#include <vector>'
        substituteInPlace deps/npm/node_modules/node-gyp/lib/build.js \
          --replace-fail "'gmake'" "'${lib.getExe gnumake}'"
        for file in \
          deps_v8_include_v8config_h \
          deps_v8_src_api_api_cc \
          deps_v8_src_base_platform-openbsd_cc \
          deps_v8_src_base_platform-posix_cc \
          deps_v8_src_base_platform_memory_h \
          deps_v8_src_base_sys-info_cc \
          deps_v8_src_execution_isolate_cc \
          deps_v8_src_flags_flag-definitions_h \
          deps_v8_src_flags_flags_cc \
          deps_v8_src_regexp_gen-regexp-special-case_cc \
          deps_v8_src_snapshot_embedded_platform-embedded-file-writer-{base_cc,base_h,generic_cc} \
          deps_v8_src_trap-handler{_h,_handler-inside-posix_cc,_handler-inside-posix_h} \
          deps_v8_src_wasm_jump-table-assembler_{cc,h} \
          deps_v8_third_party_abseil-cpp_absl_base_{config_h,internal_sysinfo_cc} \
          src_cares_wrap_h \
          tools_v8_gypfiles_{features_gypi,v8_gyp}; do
          patch -p0 --fuzz=0 < "${ports}/patch-$file"
        done
      '';
    })
)
