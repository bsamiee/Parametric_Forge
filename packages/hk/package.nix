{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.hk (
  finalAttrs: old: {
    version = "2.17.0";
    src = fetchFromGitHub {
      owner = "jdx";
      repo = "hk";
      tag = "v${finalAttrs.version}";
      hash = "sha256-4AJASC4ERb5bMiozXxp0NE8NDQWtkU6GOGI/xdEJ+CY=";
    };
    cargoHash = "sha256-0QoCOhUxMgwa0ikJZlUnYNnn1Ac/Nvrhj8gckywDPBU=";
    patches = (old.patches or [ ]) ++ [ ./file-inputs.patch ];
  }
)
