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
          ''
            makeBinaryWrapper ${lib.getExe (pythonFor pkgs)} "$out/bin/video-sheets" \
              --add-flag ${./video-sheets.py} \
              --add-flag --ffmpeg \
              --add-flag ${lib.getExe (pkgFor "ffmpeg-full")}
          ''
        )
      ];
    };
}
