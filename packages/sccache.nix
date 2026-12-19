{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sccache (
  finalAttrs: old: {
    version = "0.21.0-unstable-2026-12-19";
    src = fetchFromGitHub {
      owner = "mozilla";
      repo = "sccache";
      rev = "a3556bce5379a194e7e0c811e9b27c443221943c";
      hash = "sha256-OEYaIMmTsVOAPjqHbTqnezwNVFdmAfrpHOpH5JbhG7E=";
    };
    cargoHash = "sha256-JJD9nNVmUti2M1tILuqEgk00fixxAZ+9P4GhL7m1stQ=";
    patches = [ ];
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    meta = old.meta // {
      changelog = "https://github.com/mozilla/sccache/commits/${finalAttrs.src.rev}";
    };
  }
)
