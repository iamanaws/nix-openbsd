{
  pkgs,
  installSet,
  release,
  rootDevice,
  efiDevice,
  console,
}:
let
  inherit (pkgs) lib;
  diskId =
    part: device:
    let
      match = builtins.match "([0-9a-f]{16})[.]${part}" device;
    in
    if match == null then "" else builtins.head match;
  rootId = diskId "a" rootDevice;
  efiId = diskId "i" efiDevice;
  byName = rootDevice == "/dev/sd0a" && efiDevice == "/dev/sd0i";
  mediaId = "6e69786f62736469";
  validId =
    id:
    !builtins.elem id [
      ""
      "0000000000000000"
      mediaId
    ];
  cdName = "cd${lib.replaceStrings [ "." ] [ "" ] release.version}.iso";
  cd = pkgs.fetchurl {
    url = "https://cdn.openbsd.org/pub/OpenBSD/${release.directory}/amd64/${cdName}";
    sha256 = release.installerHash;
  };
  install = pkgs.replaceVars ./install.sh { inherit rootId efiId mediaId; };
in
assert lib.assertMsg (
  byName || (validId rootId && validId efiId)
) "The installer requires root on DUID.a and EFI on DUID.i, or /dev/sd0a and /dev/sd0i.";
pkgs.runCommand "openbsd-raw-installer"
  {
    passthru.filePath = "install.img";
    nativeBuildInputs = with pkgs; [
      libarchive
      mtools
      freebsd.makefs
      freebsd.mkimg
      python3
    ];
  }
  ''
    mkdir -p root/etc esp/efi/boot "$out"
    bsdtar -xOf ${cd} ${release.version}/amd64/bsd.rd > root/bsd.rd
    bsdtar -xOf ${cd} ${release.version}/amd64/eficdboot > eficdboot
    mcopy -i eficdboot ::/efi/boot/bootx64.efi esp/efi/boot/BOOTX64.EFI
    printf 'set tty %s\nboot /bsd.rd\n' ${lib.escapeShellArg console} > root/etc/boot.conf
    cp ${install} root/install
    cp ${installSet}/system.tgz root/system.tgz
    (cd root && sha256sum system.tgz | cut -d' ' -f1 > system.sha256)
    makefs -T 1 -t msdos -s 64m -o fat_type=16 esp.img esp
    cat > root.mtree <<'MTREE'
    /set uid=0 gid=0
    . type=dir mode=0755
    ./etc type=dir mode=0755
    ./etc/boot.conf type=file mode=0644
    ./bsd.rd type=file mode=0444
    ./install type=file mode=0444
    ./system.tgz type=file mode=0444
    ./system.sha256 type=file mode=0444
    MTREE
    makefs -T 1 -o version=1 -b 32 -F root.mtree root.ffs root
    mkimg -y -s bsd -r 0 -S 512 -H 255 -T 63 -p freebsd-ufs:=root.ffs -o nested.img
    mkimg -y -s gpt -p efi/ESP:=esp.img:1m -p openbsd-data/OpenBSD:=nested.img -o "$out/install.img"
    python3 ${../vm/disklabel.py} "$out/install.img" --disk-id ${mediaId}
  ''
