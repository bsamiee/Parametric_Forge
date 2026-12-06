{
  aws-lc,
  fetchFromGitHub,
  fetchpatch,
  pkgs,
}:
let
  upstreamPatches = [
    {
      rev = "2d26ee5c630eec3f958493da466c2122d8f75584";
      hash = "sha256-S+H0wEirFrTLRUkqH2kDVzzLXm0pEmRhQNatU8Ra1X4=";
    }
    {
      rev = "c340372545d0533fee95b49e181ba75cec086565";
      hash = "sha256-aywZmbGjd+gm62h6GAuX8tngZiB52b3pNEq0jcFfGNo=";
    }
    {
      rev = "bc4a09876518590663317c0d76bf0eb92440bd9a";
      hash = "sha256-3ipG5LTUss0MgGiltlaJJyX3jQWt9FHLRqeYpqrRWh8=";
    }
    {
      rev = "b161064bb7f824c31ce5c6480b297b8b800c326c";
      hash = "sha256-wlSW7XAEXvp4EVWYlrp2GpZyWJkoXSWDjuCiTf4YXFE=";
    }
  ];
in
pkgs.zellij-unwrapped.overrideAttrs (
  finalAttrs: old: {
    version = "0.46.1";
    src = fetchFromGitHub {
      owner = "zellij-org";
      repo = "zellij";
      tag = "v${finalAttrs.version}";
      hash = "sha256-sLH3ox4DY6JkrQAaI8IxnA7or1458gF4nEKBuPuQPI8=";
    };
    cargoHash = "sha256-qkXg4Vt+x3r1zka5htPtlO28B6bh+oiKGsinCdBASFA=";
    buildInputs = old.buildInputs ++ [ aws-lc ];
    cargoBuildNoDefaultFeatures = true;
    cargoBuildFeatures = [
      "plugins_from_target"
      "isahc/static-curl"
    ];
    dontCargoUseSystemLibs = true;
    env = old.env // {
      AWS_LC_SYS_USE_SYSTEM = 1;
      NIX_LDFLAGS = "-dead_strip_dylibs";
    };
    patches =
      map (
        patch:
        fetchpatch {
          url = "https://github.com/zellij-org/zellij/commit/${patch.rev}.patch";
          excludes = [ "CHANGELOG.md" ];
          inherit (patch) hash;
        }
      ) upstreamPatches
      ++ [
        ./synchronized-update-idle-cap.patch
        ./cli-config-on-demand.patch
        ./layout-metadata-contents-on-disk.patch
      ];
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ ];
    };
  }
)
