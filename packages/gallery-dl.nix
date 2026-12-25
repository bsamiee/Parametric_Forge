{
  fetchFromCodeberg,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.gallery-dl.override { inherit yt-dlp; }) (old: {
  version = "1.32.23-unstable-2026-12-22";
  src = fetchFromCodeberg {
    owner = "mikf";
    repo = "gallery-dl";
    rev = "f99f1cca7ed9bcdab3c0409c44d395c0884e37d6";
    forceFetchGit = true;
    hash = "sha256-uiFnxhgsq0MBo99EWhI+DDRaMpm5EPtTp7bU8/tIIUk=";
  };
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
  meta = old.meta // {
    platforms = lib.platforms.darwin;
  };
})
