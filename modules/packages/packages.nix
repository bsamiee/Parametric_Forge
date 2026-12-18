{ config, lib, ... }:
let
  inherit (config.local) manifest;
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = {
    packageFor =
      pkgs: name:
      lib.findFirst (lib.meta.availableOn pkgs.stdenv.hostPlatform) pkgs.${name} (
        lib.optional (pkgs.local or { } ? ${name}) pkgs.local.${name}
      );
  };

  # --- [LOCAL_PACKAGES] -----------------------------------------------------------------

  perSystem =
    { config, pkgs, ... }:
    let
      available = lib.filterAttrs (_: lib.meta.availableOn pkgs.stdenv.hostPlatform);
      localPackages = available (lib.intersectAttrs manifest.recipes pkgs.local);
      transitiveDeps =
        builtins.genericClosure {
          startSet = lib.mapAttrsToList (key: _: { inherit key; }) localPackages;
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
