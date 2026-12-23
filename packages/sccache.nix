{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sccache (
  finalAttrs: old: {
    version = "0.22.0-unstable-2026-12-22";
    src = fetchFromGitHub {
      owner = "mozilla";
      repo = "sccache";
      rev = "fc358bfb5ead3d6677c672f6dd9e316bbc3c85fd";
      hash = "sha256-YCzyKtw549rCjJCV5nh3sPEUlgIVGRIdafeDxsc0bcE=";
    };
    cargoHash = "sha256-xKxV4SQc1R8v221EF6aoVT+Wnj4gRPLThIyzhca82RM=";
    patches = [ ];
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    meta = old.meta // {
      changelog = "https://github.com/mozilla/sccache/commits/${finalAttrs.src.rev}";
    };
  }
)
