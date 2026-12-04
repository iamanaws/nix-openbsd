final: prev:
let
  openbsdVersion = final.openbsd.version;
  upstream = prev.path + "/pkgs/os-specific/bsd/openbsd/pkgs";
  adapters = import (prev.path + "/pkgs/stdenv/adapters.nix") {
    inherit (prev) lib config;
    pkgs = final;
  };
in
{
  gmp6 =
    if prev.stdenv.hostPlatform.system == "x86_64-openbsd" then
      import ../pkgs/openbsd/gmp prev.gmp6
    else
      prev.gmp6;
  zlib =
    if prev.stdenv.hostPlatform.isOpenBSD then
      prev.zlib.overrideAttrs (old: {
        # The shared-library probe uses zlib's full version script: madler/zlib#960.
        env = (old.env or { }) // {
          NIX_LDFLAGS = (old.env.NIX_LDFLAGS or "") + " --undefined-version";
        };
      })
    else
      prev.zlib;
  llvmPackages_21 =
    if prev.stdenv.hostPlatform.isOpenBSD then
      prev.llvmPackages_21.overrideScope (
        _: llvmPrev: {
          compiler-rt-no-libc = llvmPrev.compiler-rt-no-libc.overrideAttrs (old: {
            buildInputs = (old.buildInputs or [ ]) ++ [ final.openbsd.include ];
            # The pinned recipe removes assert.h; 8.0 libc uses the CPU-detection builtins.
            postPatch = (old.postPatch or "") + ''
              sed -i '1i#include <assert.h>' lib/builtins/cpu_model/x86.c lib/builtins/clear_cache.c
            '';
          });
        }
      )
    else
      prev.llvmPackages_21;
  # Nixpkgs now includes these fixes; the pinned NixBSD overlay still duplicates them.
  stdenvAdapters = prev.stdenvAdapters // {
    inherit (adapters) makeStatic makeStaticBinaries;
  };
  freebsd =
    if prev.stdenv.hostPlatform.isLinux then
      prev.freebsd.overrideScope (
        _: _:
        prev.lib.genAttrs [ "makefs" "mkimg" ] (
          name:
          # NixBSD applies its image-tool fixes outside the FreeBSD scope.
          prev.freebsd.${name}.overrideAttrs (old: {
            meta = old.meta // {
              platforms = old.meta.platforms ++ prev.lib.platforms.linux;
            };
          })
        )
      )
    else
      prev.freebsd;
  tcl = prev.tcl.overrideAttrs (old: {
    # The pinned NixBSD overlay hardcodes the previous OpenBSD release.
    configureFlags = map (
      flag:
      if flag == "tcl_cv_sys_version=OpenBSD-7.9" then
        "tcl_cv_sys_version=OpenBSD-${openbsdVersion}"
      else
        flag
    ) old.configureFlags;
  });
  openbsd = prev.openbsd.overrideScope (
    openbsdFinal: openbsdPrev: {
      wrapperDir = openbsdPrev.wrapperDir or (import ../pkgs/openbsd/runtime-paths.nix).wrapperDir;
      vi = openbsdFinal.callPackage ../pkgs/openbsd/vi.nix { };
      kbd = openbsdFinal.callPackage ../pkgs/openbsd/kbd.nix { };
      ksh = openbsdFinal.callPackage ../pkgs/openbsd/ksh.nix { };
      nologin = openbsdFinal.callPackage ../pkgs/openbsd/nologin.nix { };
      rcctl = openbsdFinal.callPackage ../pkgs/openbsd/rcctl.nix { };
      resolvd = openbsdFinal.callPackage ../pkgs/openbsd/resolvd.nix { };
      inherit (final.callPackage ../pkgs/openbsd/source.nix { }) source version;
      dhcpleased = openbsdPrev.dhcpleased.overrideAttrs (old: {
        # OpenBSD 8.0 re-executes the daemon through libutil's getexecpath.
        buildInputs = old.buildInputs ++ [ openbsdFinal.libutil ];
        meta = old.meta // {
          mainProgram = "dhcpleased";
        };
      });
      dhcpleasectl = openbsdPrev.dhcpleasectl.overrideAttrs (old: {
        meta = old.meta // {
          mainProgram = "dhcpleasectl";
        };
      });
      slaacd = openbsdPrev.slaacd.overrideAttrs (old: {
        buildInputs = old.buildInputs ++ [ openbsdFinal.libutil ];
        meta = old.meta // {
          mainProgram = "slaacd";
        };
      });
      slaacctl = openbsdPrev.slaacctl.overrideAttrs (old: {
        meta = old.meta // {
          mainProgram = "slaacctl";
        };
      });
      libcMinimal = openbsdPrev.libcMinimal.overrideAttrs (old: {
        patches = map (
          patch:
          if prev.lib.hasSuffix "-skip-tags.patch" (toString patch) then
            ../pkgs/openbsd/libc-no-tags.patch
          else
            patch
        ) old.patches;
      });
      stand = (openbsdFinal.callPackage (upstream + "/stand/package.nix") { }).overrideAttrs (old: {
        nativeBuildInputs = old.nativeBuildInputs ++ [ final.buildPackages.perl ];
        postPatch = old.postPatch + ''
          stand="$BSDSRCDIR/sys/arch/amd64/stand"
          # installboot needs the BIOS second stage for softraid, including on EFI systems.
          substituteInPlace "$stand/Makefile" --replace-fail 'biosboot cdboot' 'biosboot boot cdboot'
          substituteInPlace "$stand/boot/Makefile" "$stand/efiboot/Makefile.common" \
            --replace-fail 'SOFTRAID:L' 'SOFTRAID:tl'
          substituteInPlace "$stand/boot/Makefile" \
            --replace-fail '-Ttext $(LINKADDR) --image-base=0${prev.lib.optionalString (prev.lib.versionAtLeast openbsdVersion "8.0") " --image-base=$(LINKADDR)"}' \
              '-Ttext $(LINKADDR) --image-base=$(LOADADDR) --no-dynamic-linker -T ${../pkgs/openbsd/boot.ld} --defsym=_boot_base=$(LOADADDR)'
        '';
      });
      rc =
        let
          # The pinned NixBSD rc recipe targets 7.9.
          base =
            if prev.lib.versionOlder openbsdVersion "8.0" then
              openbsdPrev.rc
            else
              (openbsdFinal.callPackage (upstream + "/rc/package.nix") { }).overrideAttrs (old: {
                # Adapt NixBSD's runtime integration to the updated rc script.
                # Its /tmp cleanup also needs GNU find/xargs syntax.
                postPatch = (old.postPatch or "") + ''
                  # Migrate host keys only when OpenSSH supports their replacement.
                  substituteInPlace "$BSDSRCDIR/etc/rc" \
                    --replace-fail ' ''${_ssh_mldsa}.pub; then' \
                      ' ''${_ssh_mldsa}.pub && ssh -Q key-plain | grep -Fxq ssh-mldsa44-ed25519; then'
                  substituteInPlace "$BSDSRCDIR/etc/rc" \
                    --replace-fail 'stat -f %Hr' '${prev.lib.getExe' openbsdFinal.stat "stat"} -f %Hr' \
                    --replace-fail 'stat -f %Lr' '${prev.lib.getExe' openbsdFinal.stat "stat"} -f %Lr' \
                    --replace-fail 'stat -qf %Hr,%Lr' '${prev.lib.getExe' openbsdFinal.stat "stat"} -qf %Hr,%Lr' \
                    --replace-fail 'proto icmp6' 'proto 58' \
                    --replace-fail 'proto carp' 'proto 112' \
                    --replace-fail 'xargs -r0J % find -d %' 'xargs -r0I % find % -depth' \
                    --replace-fail 'xargs -r0J % mv' 'xargs -r0I % mv'
                  substituteInPlace "$BSDSRCDIR/etc/rc.d/rc.subr" \
                    --replace-fail \
                      'local _rcexec="su -fl -c ''${daemon_class} -s /bin/sh ''${daemon_user} -c"' \
                      'local _rcexec="${prev.lib.getExe openbsdFinal.su} -fl -c ''${daemon_class} -s ${final.runtimeShell} ''${daemon_user} -c"' \
                    --replace-fail '"''${_set_monitor}; \' \
                      '"''${_set_monitor}; ''${nixbsd_environment:-:}; \' \
                    --replace-fail '"$(id -R)"' '"$(${prev.lib.getExe' openbsdFinal.id "id"} -R)"' \
                    --replace-fail '"$(id -u)"' '"$(${prev.lib.getExe' openbsdFinal.id "id"} -u)"'
                '';
              });
        in
        base.overrideAttrs (old: {
          postPatch = old.postPatch + ''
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
      sys = (openbsdFinal.callPackage (upstream + "/sys/package.nix") { }).overrideAttrs (old: {
        # NixBSD still needs TMPFS for /run/wrappers.
        postPatch = old.postPatch + ''
          substituteInPlace "$BSDSRCDIR/sys/conf/GENERIC" \
            --replace-fail '#option		TMPFS' 'option		TMPFS'
        '';
      });
    }
  );
}
