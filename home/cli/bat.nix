{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.local) theme;
  cache = pkgs.runCommand "bat-cache" { nativeBuildInputs = [ pkgs.bat ]; } ''
    mkdir -p source/themes "$out"
    cp ${theme.projections.tmThemeFile} source/themes/${theme.name}.tmTheme
    cd source
    bat cache --build --source . --target "$out" > /dev/null
  '';
in
{
  home.packages = [ pkgs.bat ];

  xdg = {
    configFile."bat/config".text =
      {
        theme = theme.name;
        style = "numbers,changes,header,grid";
        wrap = "character";
        italic-text = "always";
      }
      |> lib.cli.toCommandLineGNU { }
      |> lib.concatLines;

    cacheFile = lib.genAttrs' [ "metadata.yaml" "syntaxes.bin" "themes.bin" ] (
      name:
      lib.nameValuePair "bat/${name}" {
        source = "${cache}/${name}";
        force = true;
      }
    );
  };
}
