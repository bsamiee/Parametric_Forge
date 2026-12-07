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
                      convertShapeToPath = false;
                      cleanupNumericValues.convertToPx = false;
                      convertPathData = {
                        transformPrecision = 4;
                        makeArcs = false;
                      };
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
