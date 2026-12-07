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

    # --- [GARBAGE_COLLECTION] -----------------------------------------------------------
    services.angrr = {
      enable = true;
      settings = angrrPolicy;
    };
    programs.nh.clean = {
      enable = true;
      dates = "03:15";
    };

    systemd.services = {
      # Upstream nix-daemon.service ships an empty Delegate=, which use-cgroups needs set.
      nix-daemon.serviceConfig.Delegate = true;
      angrr = {
        wantedBy = [ "nh-clean.service" ];
        before = [ "nh-clean.service" ];
      };
    };
  };
}
