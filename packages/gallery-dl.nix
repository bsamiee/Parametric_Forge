{
  fetchFromCodeberg,
  mkPackageOverride,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.gallery-dl.override { inherit yt-dlp; }) (
  _: _: {
    version = "1.32.22-unstable-2026-12-07";
    src = fetchFromCodeberg {
      owner = "mikf";
      repo = "gallery-dl";
      rev = "fc43580d54dcc0ae178b0968a7e2674c1f985710";
      # Codeberg's archive endpoint stalls without sending a byte, while git transfers answer
      forceFetchGit = true;
      hash = "sha256-G64rY4k7939OgtqUPVSAaMOJgEGbQ0z7jeTp5/AWWOk=";
    };
    passthru.nixUpdate = [ "--version=branch" ];
  }
)
