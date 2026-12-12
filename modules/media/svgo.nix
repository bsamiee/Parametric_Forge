{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.svgo =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    {
      package = lib.mkDefault (pkgFor "svgo");
      flags."--config" = pkgs.writeText "svgo.config.mjs" "export default ${
        builtins.toJSON {
          multipass = true;
          js2svg.finalNewline = true;
          plugins = [
            {
              name = "preset-default";
              params.overrides = {
                mergePaths = false;
                removeHiddenElems = false;
                cleanupIds = false;
                collapseGroups = false;
                removeDesc = false;
                removeEditorsNSData = false;
                removeMetadata = false;
                removeEmptyAttrs = false;
                removeEmptyContainers = false;
                removeUnknownsAndDefaults.keepRoleAttr = true;
                convertShapeToPath = false;
                cleanupNumericValues.convertToPx = false;
                convertPathData.makeArcs = false;
              };
            }
          ];
        }
      };";
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.media =
    { pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.svgo ];
    };
}
