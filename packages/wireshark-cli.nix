{
  fetchFromGitLab,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.wireshark-cli (
  finalAttrs: _: {
    version = "5.0.0";
    src = fetchFromGitLab {
      owner = "wireshark";
      repo = "wireshark";
      tag = "v${finalAttrs.version}";
      hash = "sha256-pEd+KOsxbu4/YmHMr3ohAYjh0Rzhe7/160LDf/+gxQ0=";
    };
    passthru.nixUpdate = [
      "--version=unstable"
      # rc0 marks the start of development and can predate the latest release.
      "--version-regex=^v([0-9]+\\.[0-9]+\\.[0-9]+(?:rc[1-9][0-9]*)?)$"
    ];
  }
)
