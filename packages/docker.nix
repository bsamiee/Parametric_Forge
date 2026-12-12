{
  docker-buildx,
  lib,
  pkgs,
  stdenv,
  clientOnly ? !stdenv.hostPlatform.isLinux,
}:
let

  # --- [ENGINE] -------------------------------------------------------------------------

  version = "29.10.2";
  engine = pkgs.docker.override {
    inherit clientOnly docker-buildx version;
    cliRev = "v${version}";
    cliHash = "sha256-ajyh8IE1KxnjL4xyJMMfYwX/tr6ag8DWTCwvT8LDCHI=";
    mobyRev = "docker-v${version}";
    mobyHash = "sha256-ysM/5MCuHUp//88FkBl2ce/HthSucrCENTLAmSfbvl0=";
    containerdRev = "v2.4.3";
    containerdHash = "sha256-LbxuYewsHj1FA9/UHM8eo9cVycN3fZo+t0tc7KYMdO0=";
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

engine.overrideAttrs (old: {
  passthru = removeAttrs old.passthru [ "updateScript" ] // {
    tripwire = {
      stillNeeded = lib.versionOlder pkgs.docker.version version;
      reason = "nixpkgs Docker includes the coordinated CLI, Moby and containerd update";
    };
  };
})
