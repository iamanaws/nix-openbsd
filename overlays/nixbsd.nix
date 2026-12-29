final: prev:
let
  inherit (prev) lib;
  openbsdVersion = final.openbsd.version;
in
{
  # Patch the Boost selected by Nix, even when its version changes.
  nixDependencies =
    if prev.stdenv.hostPlatform.system == "x86_64-openbsd" then
      prev.nixDependencies.overrideScope (
        _: deps: {
          boost = deps.boost.overrideAttrs (old: {
            patches = (old.patches or [ ]) ++ [ ../pkgs/openbsd/boost-context-ibt.patch ];
          });
        }
      )
    else
      prev.nixDependencies;
  onetbb =
    if prev.stdenv.hostPlatform.isOpenBSD then
      prev.onetbb.overrideAttrs (old: {
        # libc++ no longer supplies std::equal through a transitive include.
        postPatch = (old.postPatch or "") + ''
          substituteInPlace include/oneapi/tbb/concurrent_queue.h \
            --replace-fail '#include "cache_aligned_allocator.h"' '#include "cache_aligned_allocator.h"
          #include <algorithm>'
        '';
      })
    else
      prev.onetbb;
  gmp6 =
    if prev.stdenv.hostPlatform.system == "x86_64-openbsd" then
      import ../pkgs/openbsd/gmp prev.gmp6
    else
      prev.gmp6;
  # The Linux seed build reaches gnulib through man-db. Its source fetch
  # only needs Git, without the prebuilt Rust toolchain.
  gnulib = prev.gnulib.override {
    fetchgit = prev.fetchgit.override (args: {
      git = args.git.override { rustSupport = false; };
    });
  };
  openbsd = prev.openbsd.overrideScope (
    openbsdFinal: openbsdPrev:
    let
      networkTool =
        name:
        openbsdPrev.${name}.overrideAttrs (old: {
          meta = old.meta // {
            mainProgram = name;
          };
        });
    in
    {
      wrapperDir = openbsdPrev.wrapperDir or (import ../pkgs/openbsd/runtime-paths.nix).wrapperDir;
      localeData = final.buildPackages.callPackage ../pkgs/openbsd/locales.nix {
        inherit (openbsdFinal) source version;
      };
      vi = openbsdFinal.callPackage ../pkgs/openbsd/vi.nix { };
      kbd = openbsdFinal.callPackage ../pkgs/openbsd/kbd.nix { };
      ksh = openbsdFinal.callPackage ../pkgs/openbsd/ksh.nix { };
      nologin = openbsdFinal.callPackage ../pkgs/openbsd/nologin.nix { };
      rcctl = openbsdFinal.callPackage ../pkgs/openbsd/rcctl.nix { };
      resolvd = openbsdFinal.callPackage ../pkgs/openbsd/resolvd.nix { };
      inherit (final.callPackage ../pkgs/openbsd/source.nix { }) source version;
      dhcpleased = networkTool "dhcpleased";
      dhcpleasectl = networkTool "dhcpleasectl";
      slaacd = networkTool "slaacd";
      slaacctl = networkTool "slaacctl";
      libcurses = openbsdPrev.libcurses.overrideAttrs (
        old:
        {
          # Debug header paths otherwise bring the compiler into the runtime closure.
          postInstall = (old.postInstall or "") + ''
            find "$out/lib" -type f \( -name '*.a' -o -name '*.so.*' \) \
              -exec "''${STRIP:-strip}" --strip-debug {} +
          '';
        }
        // lib.optionalAttrs prev.stdenv.buildPlatform.isLinux {
          disallowedReferences = (old.disallowedReferences or [ ]) ++ [ prev.stdenv.cc ];
        }
      );
      libcMinimal = openbsdPrev.libcMinimal.overrideAttrs (old: {
        patches = map (
          patch:
          if lib.hasSuffix "-skip-tags.patch" (toString patch) then
            ../pkgs/openbsd/libc-no-tags.patch
          else
            patch
        ) old.patches;
      });
      stand = openbsdPrev.stand.overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [ final.buildPackages.perl ];
        postPatch = old.postPatch + ''
          stand="$BSDSRCDIR/sys/arch/amd64/stand"
          # installboot needs the BIOS second stage for softraid, including on EFI systems.
          substituteInPlace "$stand/Makefile" --replace-fail 'biosboot cdboot' 'biosboot boot cdboot'
          substituteInPlace "$stand/boot/Makefile" "$stand/efiboot/Makefile.common" \
            --replace-fail 'SOFTRAID:L' 'SOFTRAID:tl'
          substituteInPlace "$stand/boot/Makefile" \
            --replace-fail '-Ttext $(LINKADDR) --image-base=0${lib.optionalString (lib.versionAtLeast openbsdVersion "8.0") " --image-base=$(LINKADDR)"}' \
              '-Ttext $(LINKADDR) --image-base=$(LOADADDR) --no-dynamic-linker -T ${../pkgs/openbsd/boot.ld} --defsym=_boot_base=$(LOADADDR)'
        '';
      });
      rc = openbsdPrev.rc.overrideAttrs (old: {
        # The 8.0 boot phases do not apply to the 7.9 upgrade image.
        patches = map (
          patch:
          if openbsdVersion == "7.9" && builtins.baseNameOf patch == "boot-phases.patch" then
            final.fetchurl {
              url = "https://raw.githubusercontent.com/NixOS/nixpkgs/8e56e26b262bdca13c4bff7002c7c88b23b2a5ce/pkgs/os-specific/bsd/openbsd/pkgs/rc/boot-phases.patch";
              hash = "sha256-YP3KjUTeUzjKOSSOc6e3LKM75I/l0Qlcu0+couZRCHc=";
            }
          else
            patch
        ) old.patches;
        postPatch =
          old.postPatch
          + lib.optionalString (lib.versionAtLeast openbsdVersion "8.0") ''
            # Migrate host keys only when OpenSSH supports their replacement.
            substituteInPlace "$BSDSRCDIR/etc/rc" \
              --replace-fail ' ''${_ssh_mldsa}.pub; then' \
                ' ''${_ssh_mldsa}.pub && ssh -Q key-plain | grep -Fxq ssh-mldsa44-ed25519; then'
            # Use GNU find and xargs for /tmp cleanup.
            substituteInPlace "$BSDSRCDIR/etc/rc" \
              --replace-fail 'xargs -r0J % find -d %' 'xargs -r0I % find % -depth' \
              --replace-fail 'xargs -r0J % mv' 'xargs -r0I % mv'
          ''
          + ''
            # rc.d prints service names without a newline; delimit the early
            # NixBSD phases just like OpenBSD's other daemon groups.
            substituteInPlace "$BSDSRCDIR/etc/rc" \
              --replace-fail 'daemon_phase 10' $'echo -n "starting system services:"\ndaemon_phase 10' \
              --replace-fail 'daemon_phase 20' $'daemon_phase 20\necho "."' \
              --replace-fail "echo 'starting network'" "echo -n 'starting network:'" \
              --replace-fail 'daemon_phase 30' $'daemon_phase 30\necho "."'
            # vmd is not installed unless its service is configured.
            substituteInPlace "$BSDSRCDIR/etc/rc" \
              --replace-fail 'if /etc/rc.d/vmd check > /dev/null; then' \
                'if [[ -x /etc/rc.d/vmd ]] && /etc/rc.d/vmd check > /dev/null; then'
            # Networking is configured by NixBSD services. Traditional setup and
            # recovery tools are only available when explicitly installed.
            substituteInPlace "$BSDSRCDIR/etc/rc" \
              --replace-fail 'sh /etc/netstart' '[[ ! -f /etc/netstart ]] || sh /etc/netstart' \
              --replace-fail 'if [[ ! -f $_isakmpd_key ]]; then' \
                'if [[ ''${isakmpd_flags:-NO} != NO && ! -f $_isakmpd_key ]]; then' \
              --replace-fail 'if [[ ! -f $_iked_key ]]; then' \
                'if [[ ''${iked_flags:-NO} != NO && ! -f $_iked_key ]]; then' \
              --replace-fail 'if [[ -d /var/crash ]]; then' \
                'if [[ -d /var/crash ]] && command -v savecore >/dev/null; then' \
              --replace-fail '/usr/libexec/vi.recover' '${openbsdFinal.vi.recover}/libexec/vi.recover'
          '';
      });
    }
  );
}
