{
  fetchFromCodeberg,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  yt-dlp,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.gallery-dl.override { inherit yt-dlp; }) {
  version = "1.32.22-unstable-2026-12-11";
  src = fetchFromCodeberg {
    owner = "mikf";
    repo = "gallery-dl";
    rev = "b246846c7cafce4914643ae799370885a1e1208d";
    # Codeberg's archive endpoint stalls without sending a byte, while git transfers answer
    forceFetchGit = true;
    hash = "sha256-rqRTi2nJa3JBckXRjVmSPB9wq6FJgnJME5oaYqpR1Io=";
  };
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
}
