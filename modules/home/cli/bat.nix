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

      # --- [CACHE] ----------------------------------------------------------------------
      batCache = pkgs.runCommand "bat-cache" { nativeBuildInputs = [ pkgs.bat ]; } ''
        mkdir -p source/themes "$out"
        cp ${theme.projections.tmThemeFile} source/themes/${theme.name}.tmTheme
        cd source
        bat cache --build --source . --target "$out" > /dev/null
      '';
    in
    {
      home.packages = [ pkgs.bat ];

      xdg = {
        # --- [CONFIG] -------------------------------------------------------------------
        configFile."bat/config".text =
          {
            theme = theme.name;
            style = "numbers,changes,header,grid";
            wrap = "character";
            italic-text = "always";
          }
          |> lib.cli.toCommandLineGNU { }
          |> lib.concatLines;

        # --- [THEME_CACHE] --------------------------------------------------------------
        cacheFile = lib.genAttrs' [ "metadata.yaml" "syntaxes.bin" "themes.bin" ] (
          name:
          lib.nameValuePair "bat/${name}" {
            source = "${batCache}/${name}";
            force = true;
          }
        );
      };
    };
}
