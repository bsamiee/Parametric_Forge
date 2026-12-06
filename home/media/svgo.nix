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
    inherit (pkgs.svgo-current) pname version meta;
    paths = [ pkgs.svgo-current ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram "$out/bin/svgo" --add-flags "--config ${svgoConfig}"
    '';
  };
in
{
  home.packages = [ svgo ];
}
