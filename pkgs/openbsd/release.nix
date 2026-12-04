let
  pins = builtins.fromJSON (builtins.readFile ./releases.json);
  current = builtins.fromJSON (builtins.readFile ./current.json);
in
{
  inherit (pins) default;
  names = builtins.attrNames pins.releases ++ [ "current" ];
  get =
    name:
    if name == "current" then
      current
      // {
        id = "${current.version}-current-${current.rev}";
        errata = null;
        directory = "snapshots";
      }
    else
      pins.releases.${name}
      // {
        version = name;
        id = name;
        errata = ./errata + "/${name}.json";
        directory = name;
      };
}
