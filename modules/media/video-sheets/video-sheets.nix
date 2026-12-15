{ pythonFor, ... }:
{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.media =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    {

      # --- [PACKAGES]

      home.packages = [
        (pkgs.runCommandLocal "video-sheets"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "video-sheets";
          }
          # argparse names the program after the script file the interpreter runs
          ''
            makeBinaryWrapper ${pkgs.writeScriptBin "video-sheets" "#!${lib.getExe (pythonFor pkgs)}\n${builtins.readFile ./video-sheets.py}"}/bin/video-sheets "$out/bin/video-sheets" \
              --add-flag --ffmpeg \
              --add-flag ${lib.getExe (pkgFor "ffmpeg-full")}
          ''
        )
      ];
    };
}
