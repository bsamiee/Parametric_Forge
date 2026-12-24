{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.tombi (
  finalAttrs: old: {
    version = "1.12.5";
    src = fetchFromGitHub {
      owner = "tombi-toml";
      repo = "tombi";
      tag = "v${finalAttrs.version}";
      hash = "sha256-CpmIu74gpNLzPvyzqsdVdgG6SF8IbMEaH9n0g6qc0Rg=";
    };
    cargoHash = "sha256-12EssIg614whrXQc1plvNBBKHuZdlzq8yNbZ0dUyaSE=";
    patches = (old.patches or [ ]) ++ [ ./hidden-schemas.patch ];
  }
)
