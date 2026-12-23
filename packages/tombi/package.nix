{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.tombi (
  finalAttrs: old: {
    version = "1.12.2";
    src = fetchFromGitHub {
      owner = "tombi-toml";
      repo = "tombi";
      tag = "v${finalAttrs.version}";
      hash = "sha256-7U0y6lYPMo0hpH0zoUmhmD/aecSe7kaoY0IQBJFZ2Wg=";
    };
    cargoHash = "sha256-12EssIg614whrXQc1plvNBBKHuZdlzq8yNbZ0dUyaSE=";
    patches = (old.patches or [ ]) ++ [ ./hidden-schemas.patch ];
  }
)
