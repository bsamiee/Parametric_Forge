{ pythonFor, ... }:
{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.media =
    { lib, pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [
        (pkgs.writeScriptBin "video-sheets" ''
          #!${lib.getExe (pythonFor pkgs)}
          ${builtins.replaceStrings [ "@ffmpeg@" ] [ (lib.getExe pkgs.ffmpeg-full) ] (
            builtins.readFile ./video-sheets.py
          )}
        '')
      ];
    };
}
