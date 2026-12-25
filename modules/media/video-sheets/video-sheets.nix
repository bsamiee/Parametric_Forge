{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.media =
    { lib, pkgs, ... }:
    {

      home.packages = [
        (pkgs.writeScriptBin "video-sheets" ''
          #!${lib.getExe pkgs.local.python}
          ${builtins.replaceStrings [ "@ffmpeg@" ] [ (lib.getExe pkgs.ffmpeg-full) ] (
            builtins.readFile ./video-sheets.py
          )}
        '')
      ];
    };
}
