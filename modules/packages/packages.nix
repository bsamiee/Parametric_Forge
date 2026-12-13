{ config, lib, ... }:
let
  inherit (config.local) manifest;

  # --- [PACKAGE_GRAPH] ------------------------------------------------------------------

  localPackageNames = lib.attrNames manifest.recipes;
  localPkgDeps =
    known: name:
    lib.filter (dep: dep != name && known ? ${dep} && lib.isDerivation known.${dep}) (
      lib.attrNames (known.${name}.override.__functionArgs or { })
    );
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit localPackageNames localPkgDeps; };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  perSystem =
    { config, pkgs, ... }:
    let
      available = lib.filterAttrs (_: lib.meta.availableOn pkgs.stdenv.hostPlatform);
      localPackages = available (lib.getAttrs localPackageNames pkgs.local);
      transitiveDeps =
        builtins.genericClosure {
          startSet = lib.mapAttrsToList (key: _: { inherit key; }) localPackages;
          operator = { key }: map (dep: { key = dep; }) (localPkgDeps pkgs.local key);
        }
        |> lib.catAttrs "key";
      extraNames =
        transitiveDeps
        ++ lib.attrNames manifest.tools.dotnet
        ++ lib.optional (pkgs.local ? deploy-rs) "deploy-rs"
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
