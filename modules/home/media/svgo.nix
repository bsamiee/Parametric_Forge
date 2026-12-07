{
  flake.modules.homeManager.media =
    {
      pkgFor,
      pkgs,
      ...
    }:
    let
      # --- [WRAPPER] --------------------------------------------------------------------
      svgoBase = pkgFor "svgo";
      svgo = pkgs.symlinkJoin {
        inherit (svgoBase) pname version meta;
        paths = [ svgoBase ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/svgo" --add-flag --config --add-flag ${./svgo.config.mjs}
        '';
      };
    in
    {
      home.packages = [ svgo ];
    };
}
