{
  fetchzip,
  ffmpeg-full,
  lib,
  pkgs,
}:
(pkgs.yt-dlp.override { ffmpeg-headless = ffmpeg-full; }).overrideAttrs (
  finalAttrs: old: {
    version = "2026.12.03.232933";
    src = fetchzip {
      url = "https://github.com/yt-dlp/yt-dlp-nightly-builds/releases/download/${finalAttrs.version}/yt-dlp.tar.gz";
      hash = "sha256-O60VzW3xHWlvRHq9xxzWPo3jyzF84pBQJ5rtp8ncmkw=";
    };
    postPatch = old.postPatch + "rm -r README.txt yt-dlp.1 completions\n";
    makeWrapperArgs = map (arg: lib.removePrefix "\"" (lib.removeSuffix "\"" arg)) old.makeWrapperArgs;
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ "--use-github-releases" ];
    };
  }
)
