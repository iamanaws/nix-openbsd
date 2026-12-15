{
  cross,
  nixbsdSource,
  nativeSystem,
  buildNativeSystem ? false,
  hostPkgs,
  pkgs ? cross.buildPackages,
  rootSize ? "4g",
  console ? "com0",
  diskId ? null,
}:
let
  inherit (pkgs) lib;
  source = nixbsdSource;
  # Other image builders fetch the same amd64 boot inputs without Linux build dependencies.
  guestInput =
    package:
    if pkgs.stdenv.hostPlatform.system == cross.buildPackages.stdenv.hostPlatform.system then
      package
    else
      let
        path = builtins.unsafeDiscardStringContext package.outPath;
      in
      builtins.appendContext path { "${path}".path = true; };
  # Linux assembles an already-built native closure, fetched from the cache.
  path = builtins.unsafeDiscardStringContext nativeSystem.outPath;
  system =
    if buildNativeSystem then
      nativeSystem
    else
      builtins.appendContext path {
        "${path}" = {
          path = true;
        };
      };
  registration = pkgs.closureInfo { rootPaths = [ system ]; };
  database =
    pkgs.runCommand "native-system-database" { nativeBuildInputs = [ hostPkgs.nix.nix-cli ]; }
      ''
        nix-store --store "local?root=$TMP/store" --load-db < ${registration}/registration
        mkdir -p $out
        cp -a "$TMP/store/nix/var/nix/db" $out/db
      '';
  # The image copier rejects overlapping destinations. Keep the database and
  # generation profiles in one tree instead of copying /nix/var/nix twice.
  layout = pkgs.runCommand "native-system-layout" { } ''
    mkdir -p $out/boot/efi $out/var/{db,run} $out/etc
    mkdir -p $out/nix/var/nix/profiles
    cp -a ${database}/db $out/nix/var/nix/db
    ln -s ${system} $out/nix/var/nix/profiles/system-1-link
    ln -s system-1-link $out/nix/var/nix/profiles/system
    install -d -m 700 $out/var/authpf
    install -m 600 /dev/null $out/var/db/host.random
    ${lib.getExe' pkgs.python3 "python3"} ${./seed.py} reserve $out/etc/random.seed
  '';
  devices = guestInput (
    (cross.openbsd.callPackage (source + "/lib/openbsd-makedev-mtree.nix") {
      # Generate the guest's device list using a shell that runs on the build host.
      makedev = cross.openbsd.makedev.override { runtimeShell = cross.buildPackages.runtimeShell; };
    }).overrideAttrs
      (old: {
        # MAKEDEV uses the accounts from its own source tree (including wscons on -current).
        buildCommand =
          builtins.replaceStrings
            [ "chmod() {" ]
            [
              ''
                while IFS=: read -r name _ uid _; do uidmap["$name"]=$uid; done < ${cross.openbsd.source}/etc/master.passwd
                while IFS=: read -r name _ gid _; do gidmap["$name"]=$gid; done < ${cross.openbsd.source}/etc/group
                chmod() {''
            ]
            old.buildCommand;
      })
  );
  bootloader = guestInput cross.openbsd.stand;
  makedev = guestInput cross.openbsd.makedev;
  boot = pkgs.runCommand "native-system-boot" { } ''
    mkdir -p $out/nixos
    cat > $out/nixos/default.conf <<CONF
    set tty ${console}
    set image ${system}/kernel
    set init ${system}/bin/activate-init-native
    CONF
    cp $out/nixos/default.conf $out/nixos/1.conf
  '';
  esp = pkgs.runCommand "native-system-esp" { } ''
    mkdir -p $out/efi/boot
    cp ${bootloader}/bin/BOOTX64.EFI $out/efi/boot/BOOTX64.EFI
  '';
  # The installer extracts the initial generation onto a prepared filesystem.
  # Its disklabel, device nodes and random seeds belong to the target machine.
  installSet = pkgs.runCommand "openbsd-native-install-set" { } ''
    mkdir -p root/{dev,tmp,usr/mdec}
    cp -R ${layout}/. root/
    chmod -R u+w root
    rm root/etc/random.seed root/var/db/host.random
    chmod 1777 root/tmp
    chmod 700 root/var/authpf
    cp -R ${boot}/nixos root/boot/
    cp ${bootloader}/bin/{biosboot,boot,BOOTIA32.EFI,BOOTX64.EFI} root/usr/mdec/
    sed 's,^/,,' ${registration}/store-paths > store-paths
    mkdir -p "$out"
    tar --format=gnu --sort=name --mtime=@1 --owner=0 --group=0 --numeric-owner \
      -czf "$out/system.tgz" -C "$PWD/root" . -C / -T "$PWD/store-paths"
  '';
  rootPartition = import (source + "/lib/make-partition-image.nix") {
    inherit pkgs lib;
    label = "nixos";
    filesystem = "ufs";
    ufsVersion = "1";
    totalSize = rootSize;
    makeRootDirs = true;
    nixStorePath = "/nix/store";
    nixStoreClosure = [ system ];
    contents = [
      {
        target = "/";
        source = layout;
      }
      {
        target = "/boot";
        source = boot;
      }
      {
        target = "/dev/MAKEDEV";
        source = "${makedev}/bin/MAKEDEV";
      }
    ];
    extraMtree = "${devices}/mtree";
    extraMtreeContents = "${devices}/dev";
    extraMtreeContentsDest = "/";
  };
  root = rootPartition.overrideAttrs (old: {
    # Avoid writing zeros across the unused filesystem space.
    buildCommand = builtins.replaceStrings [ "/bin/makefs " ] [ "/bin/makefs -Z " ] old.buildCommand;
  });
  dataPartition = import (source + "/lib/make-disk-image.nix") {
    inherit pkgs lib;
    partitions = [ (root // { tooLargeIntermediate = false; }) ];
    format = "raw";
    partitionTableType = "bsd";
  };
  data = dataPartition.overrideAttrs (old: {
    # Relocate the nested label after the outer GPT layout is known.
    buildCommand = builtins.replaceStrings [ "-r 34 " ] [ "-r 0 " ] old.buildCommand;
  });
  efi = import (source + "/lib/make-partition-image.nix") {
    inherit pkgs lib;
    label = "ESP";
    filesystem = "efi";
    totalSize = "64m";
    contents = [
      {
        target = "/";
        source = esp;
      }
    ];
  };
  raw =
    pkgs.runCommand "openbsd-native-system"
      {
        nativeBuildInputs = [ pkgs.freebsd.mkimg ];
        passthru.filename = "openbsd-native-system.img";
      }
      ''
        mkdir -p $out/nix-support
        # Leave root last for offline growth; align EFI to 1 MiB.
        mkimg -y -s gpt -f raw -o $out/openbsd-native-system.img \
          -p efi/ESP:=${efi}:1m \
          -p openbsd-data/nixbsd-disk-image:=${data}/${data.filename}
      '';
  image = raw.overrideAttrs (old: {
    nativeBuildInputs = old.nativeBuildInputs ++ [
      pkgs.python3
      hostPkgs.qemu_kvm
    ];
    buildCommand = old.buildCommand + ''
      python3 ${./disklabel.py} "$out/${raw.filename}" ${
        lib.optionalString (diskId != null) "--disk-id ${lib.escapeShellArg diskId}"
      }
      python3 ${./seed.py} locate "$out/${raw.filename}" > "$out/random-seed-offset"
      qemu-img convert -f raw -O qcow2 "$out/${raw.filename}" "$out/openbsd-native.qcow2"
      rm "$out/${raw.filename}"
      echo "file qcow2-image $out/openbsd-native.qcow2" > "$out/nix-support/hydra-build-products"
    '';
    passthru = old.passthru // {
      filename = "openbsd-native.qcow2";
      # Other image hosts fetch these exact amd64 outputs from the release cache.
      guestInputs = { inherit bootloader devices makedev; };
    };
  });
  rawImage =
    pkgs.runCommand "openbsd-native-raw-image"
      {
        nativeBuildInputs = [ hostPkgs.qemu_kvm ];
        passthru = {
          filename = "disk.img";
          format = "raw";
        };
      }
      ''
        mkdir -p $out/nix-support
        qemu-img convert -f qcow2 -O raw ${image}/${image.filename} $out/disk.img
        cp ${image}/random-seed-offset $out/random-seed-offset
        echo "file raw-image $out/disk.img" > $out/nix-support/hydra-build-products
      '';
in
{
  inherit image rawImage installSet;
}
