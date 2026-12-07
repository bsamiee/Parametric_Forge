{
  flake.modules.nixos.base =
    { config, ... }:
    {

      # --- [DAEMON] ---------------------------------------------------------------------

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
      # Upstream nix-daemon.service sets an empty Delegate=, and use-cgroups needs it true
      systemd.services.nix-daemon.serviceConfig.Delegate = true;

      # --- [GARBAGE_COLLECTION] ---------------------------------------------------------

      services.angrr = {
        enable = true;
        settings = config.local.nix.angrrPolicy;
      };
      programs.nh.clean = {
        enable = true;
        dates = "03:15";
      };
      systemd.services.angrr = {
        wantedBy = [ "nh-clean.service" ];
        before = [ "nh-clean.service" ];
      };
    };
}
