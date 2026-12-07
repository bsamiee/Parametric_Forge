{ config, ... }:
let
  inherit (config.local.lib) angrrPolicy;
in
{
  flake.modules.nixos.base = {
    # --- [DAEMON] -----------------------------------------------------------------------
    nix.settings = {
      experimental-features = [
        "auto-allocate-uids"
        "cgroups"
      ];
      trusted-users = [ "@wheel" ];
      auto-allocate-uids = true;
      use-cgroups = true;
      auto-optimise-store = true;
    };

    # Upstream nix-daemon.service ships an empty Delegate=, which use-cgroups needs set.
    systemd.services = {
      nix-daemon.serviceConfig.Delegate = true;
      nh-clean.after = [ "angrr.service" ];
    };

    # --- [GARBAGE_COLLECTION] -----------------------------------------------------------
    services.angrr = {
      enable = true;
      timer.enable = true;
      settings = angrrPolicy;
    };

    programs.nh.clean = {
      enable = true;
      dates = "03:15";
      extraArgs = "--keep 3 --keep-since 3d --no-gcroots";
    };
  };
}
