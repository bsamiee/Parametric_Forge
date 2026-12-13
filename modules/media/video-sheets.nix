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
        (pkgs.writeShellApplication {
          name = "video-sheets";
          text = ''exec ${lib.getExe (pythonFor pkgs)} ${./video-sheets.py} --ffmpeg ${lib.getExe (pkgFor "ffmpeg-full")} "$@"'';
        })
      ];
    };
}
