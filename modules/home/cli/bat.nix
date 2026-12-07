{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme;
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.bat ];

      # --- [CONFIG] ---------------------------------------------------------------------

      xdg.configFile."bat/config".text =
        {
          theme = theme.name;
          style = "numbers,changes,header,grid";
          wrap = "character";
          italic-text = "always";
        }
        |> lib.cli.toCommandLineGNU { }
        |> lib.concatLines;

      # --- [THEME_CACHE] ----------------------------------------------------------------

      # programs.bat rebuilds the cache in an activation step on every switch
      xdg.cacheFile.bat = {
        source =
          let
            source = pkgs.linkFarm "bat-source" {
              "themes/${theme.name}.tmTheme" = theme.projections.tmThemeFile;
            };
          in
          pkgs.runCommand "bat-cache" { nativeBuildInputs = [ pkgs.bat ]; } ''
            bat cache --build --source ${source} --target "$out" >/dev/null
          '';
        recursive = true;
        force = true;
      };
    };
}
