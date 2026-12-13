{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.svgo =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      defaults = {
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
      };
    in
    {
      package = lib.mkDefault (pkgFor "svgo");
      flags."--config" = pkgs.writeText "svgo.config.mjs" ''
        import { loadConfig } from '${config.package}/lib/svgo/lib/svgo-node.js';

        export default (await loadConfig()) ?? ${builtins.toJSON defaults};
      '';
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.media =
    { pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.svgo ];
    };
}
