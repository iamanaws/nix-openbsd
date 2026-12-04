# OpenBSD ports devel/gmp, a0405f41a19c7b630930de0591709614ffcc375f.
# Its amd64 routines have IBT landing pads and use the generic x86-64 CPU model.
# Keep the patches local because GMP is used to bootstrap fetchurl.
gmp:
gmp.overrideAttrs (old: {
  configureFlags = map (
    flag: if flag == "--enable-fat" then "--disable-fat" else flag
  ) old.configureFlags;
  patchFlags = [ "-p0" ];
  patches = (old.patches or [ ]) ++ [
    ./patch-mpn_x86_64_x86_64-defs_m4
    ./patch-mpn_x86_64_k8_mul_basecase_asm
    ./patch-mpn_x86_64_k8_mullo_basecase_asm
    ./patch-mpn_x86_64_k8_mulmid_basecase_asm
    ./patch-mpn_x86_64_k8_redc_1_asm
    ./patch-mpn_x86_64_k8_sqr_basecase_asm
    ./patch-mpn_x86_64_mod_34lsub1_asm
  ];
})
