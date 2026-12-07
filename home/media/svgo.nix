{ pkgs, ... }:
let
  svgoConfig = pkgs.writeText "svgo.config.mjs" ''
    export default {
      multipass: true,
      js2svg: { finalNewline: true },
      plugins: [
        {
          name: "preset-default",
          params: {
            overrides: {
              mergePaths: false,
              removeHiddenElems: false,
              cleanupIds: false,
              collapseGroups: false,
              removeEditorsNSData: false,
              convertShapeToPath: false,
              cleanupNumericValues: { convertToPx: false },
              convertPathData: { transformPrecision: 4, makeArcs: false },
            },
          },
        },
      ],
    };
  '';
  svgo = pkgs.symlinkJoin {
    inherit (pkgs.local.svgo) pname version meta;
    paths = [ pkgs.local.svgo ];
    nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/svgo" --add-flag --config --add-flag ${svgoConfig}
    '';
  };
in
{
  home.packages = [ svgo ];
}
