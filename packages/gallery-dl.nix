{
  fetchFromCodeberg,
  mkPackageOverride,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.gallery-dl.override { inherit yt-dlp; }) (
  _: _: {
    version = "1.32.21-unstable-2026-12-03";
    src = fetchFromCodeberg {
      owner = "mikf";
      repo = "gallery-dl";
      rev = "f43519b0efa89c52b89fb8a806f9013a1324bd81";
      hash = "sha256-emzTsqBCoG0q3aE6FJh3d3P6Gt3E0JMV0J9FE44yQZw=";
    };
    passthru.nixUpdate = [ "--version=branch" ];
  }
)
