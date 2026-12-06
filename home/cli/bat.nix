{
  lib,
  pkgs,
  theme,
  ...
}:
let
  cache = pkgs.runCommand "bat-cache" { nativeBuildInputs = [ pkgs.bat ]; } ''
    mkdir -p source/themes "$out"
    cp ${theme.projections.tmThemeFile} source/themes/dracula.tmTheme
    cd source
    bat cache --build --source . --target "$out" > /dev/null
  '';
in
{
  home.packages = [ pkgs.bat ];

  xdg = {
    configFile."bat/config".text = lib.concatLines (
      lib.cli.toCommandLineGNU { } {
        theme = "dracula";
        style = "numbers,changes,header,grid";
        wrap = "character";
        italic-text = "always";
      }
    );

    cacheFile = lib.genAttrs' [ "metadata.yaml" "syntaxes.bin" "themes.bin" ] (
      name:
      lib.nameValuePair "bat/${name}" {
        source = "${cache}/${name}";
        force = true;
      }
    );
  };
}
