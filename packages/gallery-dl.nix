{
  fetchFromCodeberg,
  mkPackageOverride,
  pkgs,
  yt-dlp,
}:
mkPackageOverride (pkgs.gallery-dl.override { inherit yt-dlp; }) (
  finalAttrs: _old: {
    version = "f43519b0efa89c52b89fb8a806f9013a1324bd81";
    src = fetchFromCodeberg {
      owner = "mikf";
      repo = "gallery-dl";
      rev = finalAttrs.version;
      hash = "sha256-emzTsqBCoG0q3aE6FJh3d3P6Gt3E0JMV0J9FE44yQZw=";
    };
    passthru.nixUpdate = [ "--version=branch" ];
  }
)
