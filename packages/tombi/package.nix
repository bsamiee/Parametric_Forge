{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.tombi (
  finalAttrs: old: {
    version = "1.12.0";
    src = fetchFromGitHub {
      owner = "tombi-toml";
      repo = "tombi";
      tag = "v${finalAttrs.version}";
      hash = "sha256-HKtBQvNKUlp6RG0Bx+AmLi2F1TZwfqyAR7Ebo/eeTWM=";
    };
    cargoHash = "sha256-eG8j+qYYKoe700ynlECITuuek466c6dCwKI+d9xXMlI=";
    patches = (old.patches or [ ]) ++ [ ./hidden-schemas.patch ];
  }
)
