{
  fetchFromGitLab,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.wireshark-cli (
  finalAttrs: old: {
    version = "5.0.0";
    src = fetchFromGitLab {
      owner = "wireshark";
      repo = "wireshark";
      tag = "v${finalAttrs.version}";
      hash = "sha256-pEd+KOsxbu4/YmHMr3ohAYjh0Rzhe7/160LDf/+gxQ0=";
    };
    # Unbundled macOS CLI resolves dictionaries and plugins under the project name
    cmakeFlags =
      old.cmakeFlags
      ++ lib.optional stdenv.hostPlatform.isDarwin (lib.cmakeBool "ENABLE_SEPARATE_PROJECT_NAME" true);
    passthru.updateScript = nix-update-script {
      extraArgs = [
        "--version=unstable"
        # rc0 marks the start of development and can predate the latest release
        "--version-regex=^v([0-9]+\\.[0-9]+\\.[0-9]+(?:rc[1-9][0-9]*)?)$"
      ];
    };
  }
)
