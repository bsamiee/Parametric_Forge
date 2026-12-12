{ config, lib, ... }:
let
  inherit (config.local) manifest;

  # --- [PACKAGE_GRAPH] ------------------------------------------------------------------

  localPackageNames = lib.attrNames (
    lib.filesystem.packagesFromDirectoryRecursive {
      callPackage = lib.const;
      directory = ../../packages;
    }
  );
  localPkgDeps =
    known: name:
    known.${name}.override.__functionArgs or { }
    |> lib.attrNames
    |> lib.filter (arg: arg != name && known ? ${arg} && lib.isDerivation known.${arg});
  dotnetToolNames = lib.mapAttrsToList (_: row: builtins.head row.commands) manifest.tools.dotnet;
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit localPackageNames localPkgDeps; };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  perSystem =
    { config, pkgs, ... }:
    let
      isAvailable = lib.meta.availableOn pkgs.stdenv.hostPlatform;
      localPackages = lib.getAttrs localPackageNames pkgs.local |> lib.filterAttrs (_: isAvailable);
      transitiveDeps =
        builtins.genericClosure {
          startSet = map (name: { key = name; }) (lib.attrNames localPackages);
          operator = { key }: map (dep: { key = dep; }) (localPkgDeps pkgs.local key);
        }
        |> map (node: node.key);
    in
    {

      # --- [OPTIONS]

      options.local.apps = lib.mkOption {
        type = lib.types.attrsOf lib.types.package;
        default = { };
      };

      # --- [MODULE_ARGUMENTS]

      config._module.args = { inherit localPackages; };

      # --- [OUTPUTS]

      config.apps = lib.mapAttrs (_: drv: {
        program = drv;
        meta = { inherit (drv.meta) description; };
      }) config.local.apps;

      config.packages =
        lib.getAttrs (
          transitiveDeps ++ dotnetToolNames ++ lib.optional (pkgs.local ? deploy-rs) "deploy-rs"
        ) pkgs.local
        |> lib.filterAttrs (_: isAvailable);
    };
}
