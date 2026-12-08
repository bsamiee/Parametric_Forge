{
  flake.modules.homeManager.media =
    {
      pkgFor,
      pkgs,
      wrapPackage,
      ...
    }:
    {

      # --- [SVGO] -----------------------------------------------------------------------

      home.packages = [
        (wrapPackage {
          package = pkgFor "svgo";
          args = [
            "--add-flags"
            "--config ${pkgs.writeText "svgo.config.mjs" "export default ${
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
                      removeEditorsNSData = false;
                      removeMetadata = false;
                      removeEmptyAttrs = false;
                      removeUnknownsAndDefaults.keepRoleAttr = true;
                      convertShapeToPath = false;
                      cleanupNumericValues.convertToPx = false;
                      convertPathData.makeArcs = false;
                    };
                  }
                ];
              }
            };"}"
          ];
        })
      ];
    };
}
