{
  libevent,
  python3,
  writeText,
}:
# Keep upstream test adjustments separate from the cached package recipes.
libevent.overrideAttrs (old: {
  doCheck = true;
  patches = old.patches ++ [
    ./libevent-getaddrinfo.patch
    ./libevent-dns.patch
  ];
  # The nameserver initialization test needs a resolv.conf in the build sandbox.
  postPatch =
    let
      resolvConf = writeText "test-resolv.conf" "nameserver 127.0.0.1\n";
    in
    (old.postPatch or "")
    + ''
      substituteInPlace evdns.c \
        --replace-fail 'opts, "/etc/resolv.conf"' 'opts, "${resolvConf}"'
    '';
  nativeCheckInputs = (old.nativeCheckInputs or [ ]) ++ [ python3 ];
  preCheck = (old.preCheck or "") + ''
    patchShebangs test/check-dumpevents.py
  '';
})
