{ lib, pkgs, rev }:
# Declarative configuration for the OpenWrt boxes. Each box's modules become a `config.json`,
# deployed to the box with `apply.uc`, which applies it under OpenWrt's own `ucode`, so nothing
# needs installing there. See `docs/openwrt-config.md`.
let
  inherit (lib)
    all attrNames attrValues concatMap filter filterAttrs foldl hasPrefix isAttrs isBool isInt
    isList mapAttrs mapAttrsToList match optional replaceStrings stringToCharacters toInt unique;

  toValue = v:
    if isBool v then (if v then "1" else "0")
    else if isInt v then toString v
    else v;

  # Each package as a list of sections in file order; anonymous sections have no name.
  toSections = types: concatMap
    (type:
      let
        sections = types.${type};
        toSection = name: options: {
          inherit type name;
          options = mapAttrs (_: v: if isList v then map toValue v else toValue v)
            (filterAttrs (_: v: v != null) options);
        };
      in
      if isList sections then map (toSection null) sections
      else mapAttrsToList toSection sections)
    (attrNames types);

  secretsOf = value:
    if isAttrs value && value ? secret then [ value.secret ]
    else if isAttrs value then concatMap secretsOf (attrValues value)
    else if isList value then concatMap secretsOf value
    else [ ];

  # UCI silently drops a section whose name it doesn't accept, so check names here.
  validType = n: match "[A-Za-z0-9_-]+" n != null;
  validName = n: match "[A-Za-z0-9_]+" n != null;
  invalidNames = packages: concatMap
    (pkg: concatMap
      (s: optional (!validType s.type) "${pkg}.${s.type}"
        ++ optional (s.name != null && !validName s.name) "${pkg}.${s.name}"
        ++ map (o: "${pkg}.${s.type}.${o}") (filter (o: !validName o) (attrNames s.options)))
      packages.${pkg})
    (attrNames packages);

  octal = s: foldl (acc: d: acc * 8 + toInt d) 0 (stringToCharacters s);

  # Ties a `config.json` to the script that reads it
  version = builtins.hashString "sha256" (builtins.readFile ./apply.uc);
  script = pkgs.writeText "apply.uc"
    (replaceStrings [ "@version@" ] [ version ] (builtins.readFile ./apply.uc));
  json = pkgs.formats.json { };

  mkConfig = name: modules:
    let
      cfg = (lib.evalModules { modules = [ ./module.nix ] ++ modules; }).config;

      config = {
        inherit name version rev;
        inherit (cfg) board hostname sshTarget;
        timeout = cfg.rollbackTimeout;
        secrets = unique (secretsOf cfg.uci);
        packages = mapAttrs (_: toSections) cfg.uci;
        files = mapAttrs (_: f: { inherit (f) text; mode = octal f.mode; }) cfg.files;
      };
      invalid = invalidNames config.packages;
    in
    assert lib.assertMsg (all (hasPrefix "/") (attrNames cfg.files))
      "openwrt-config-${name}: file paths must be absolute";
    assert lib.assertMsg (invalid == [ ])
      "openwrt-config-${name}: names UCI doesn't accept: ${toString invalid}";
    pkgs.runCommand "openwrt-config-${name}"
      {
        passthru = { inherit cfg config; };
        nativeBuildInputs = [ pkgs.ucode ];
      }
      ''
        mkdir "$out"
        cp ${script} "$out/apply.uc"
        cp ${json.generate "config.json" config} "$out/config.json"

        # Syntax only: modules are loaded when the script runs
        ucode -c -o /dev/null "$out/apply.uc"
      '';
in
{
  inherit mkConfig;
}
