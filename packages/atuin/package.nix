{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.atuin (
  finalAttrs: old: {
    version = "18.26.0";
    src = fetchFromGitHub {
      owner = "atuinsh";
      repo = "atuin";
      tag = "v${finalAttrs.version}";
      hash = "sha256-M7/+0jVkwD/ojZu84YaktMqvutkN3Xc3BAv6bnDjfQY=";
    };
    cargoHash = "sha256-VmfU/3mK9uJNr/Gq16YTcw5RHRfWWDnbQvyfyLPbHA8=";
    cargoBuildFeatures = lib.remove "clipboard" old.cargoBuildFeatures;
    patches = [
      ./threads-batch.patch
      ./sync-body-limit.patch
      ./pty-proxy-hangup.patch
      ./threads-tool-output.patch
      ./zsh-init.patch
    ];
    passthru.ciWeight = 26;
  }
)
