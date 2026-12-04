{
  registryFile,
  select ? _: true,
}:
final: prev:
let
  inherit (prev) lib;
  registry = builtins.fromJSON (builtins.readFile registryFile);
  patchCommand =
    name: entry:
    let
      signed = final.fetchurl {
        url = "https://cdn.openbsd.org/pub/OpenBSD/patches/${registry.release}/${name}.patch.sig";
        hash = if builtins.isString entry then entry else entry.hash;
      };
      apply = "patch --batch --forward --fuzz=0 -p0";
    in
    if builtins.isString entry then
      ''
        ${apply} < ${signed}
      ''
    else
      ''
        ${lib.getExe' final.buildPackages.patchutils "filterdiff"} \
          ${
            lib.escapeShellArgs (map (file: "--include=${file}") entry.files)
          } ${signed} > "$TMPDIR/erratum.patch"
        test -s "$TMPDIR/erratum.patch"
        ${apply} < "$TMPDIR/erratum.patch"
      '';
in
assert lib.assertMsg (
  registryFile == null || registry.release == (prev.openbsdRelease or (import ./release.nix).default)
) "The errata registry must match the selected OpenBSD release.";
lib.optionalAttrs (registryFile != null) {
  openbsd = prev.openbsd.overrideScope (
    _: bsdPrev:
    lib.mapAttrs (
      name: entries:
      let
        pkg = bsdPrev.${name};
        applicable = builtins.filter (path: dirOf path == "common" || dirOf path == pkg.MACHINE) (
          builtins.attrNames entries
        );
        patches = lib.sortOn builtins.baseNameOf applicable;
      in
      if patches == [ ] then
        pkg
      else
        pkg.overrideAttrs (old: {
          prePatch =
            lib.concatMapStringsSep "\n" (patch: patchCommand patch entries.${patch}) patches
            + "\n"
            + (old.prePatch or "");
        })
    ) (lib.filterAttrs (name: _: select name) registry.packages)
  );
}
