{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.carapace (
  finalAttrs: _: {
    version = "1.8.6";
    src = fetchFromGitHub {
      owner = "carapace-sh";
      repo = "carapace-bin";
      tag = "v${finalAttrs.version}";
      hash = "sha256-1rPN0+gCKU7aPFiOb+CfgNEi+SUCBPDoIUWanw1WnFQ=";
    };
    vendorHash = "sha256-WT4KrMtav232mb9yBNbrizlNwK6/gGStPz27QmmN6i4=";
  }
)
