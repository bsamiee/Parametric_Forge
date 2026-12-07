{
  flake.modules.homeManager.media =
    { pkgFor, pkgs, ... }:
    {
      # --- [VIDEO_SHEETS] ---------------------------------------------------------------
      home.packages = [
        (pkgs.writeShellApplication {
          name = "video-sheets";
          runtimeInputs = [ (pkgFor "ffmpeg-full") ];
          text = builtins.readFile ./video-sheets.sh;
        })
      ];
    };
}
