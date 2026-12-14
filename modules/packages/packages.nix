{ config, lib, ... }:
let
  inherit (config.local) manifest;

  # --- [PACKAGE_GRAPH] ------------------------------------------------------------------

  localPackageNames = lib.attrNames manifest.recipes;
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit localPackageNames; };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  perSystem =
    { config, pkgs, ... }:
    let
      available = lib.filterAttrs (_: lib.meta.availableOn pkgs.stdenv.hostPlatform);
      platformPackageNames =
        lib.subtractLists manifest.darwinOnlyPackages localPackageNames
        ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin manifest.darwinOnlyPackages;
      localPackages = available (lib.getAttrs platformPackageNames pkgs.local);
      transitiveDeps =
        builtins.genericClosure {
          startSet = lib.mapAttrsToList (key: _: { inherit key; }) localPackages;
          # Recipe arguments naming local packages are its local dependencies
          operator =
            { key }:
            lib.attrNames (pkgs.local.${key}.override.__functionArgs or { })
            |> lib.filter (dep: dep != key && lib.isDerivation (pkgs.local.${dep} or null))
            |> map (dep: {
              key = dep;
            });
        }
        |> lib.catAttrs "key";
      extraNames =
        transitiveDeps ++ lib.attrNames manifest.tools.dotnet
        |> lib.filter (name: !(localPackages ? ${name}));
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

      config.packages = localPackages // available (lib.getAttrs extraNames pkgs.local);
    };
}
