{
  flake.modules.nixos.base =
    { config, lib, ... }:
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
        # NixOS sets system-features explicitly, which drops the uid-range Nix adds for auto-allocate-uids
        system-features = [ "uid-range" ];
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
        dates =
          let
            at = config.local.nix.maintenanceTime;
            pad2 = lib.fixedWidthNumber 2;
          in
          "${pad2 at.hour}:${pad2 at.minute}";
      };
      systemd.services.angrr = {
        wantedBy = [ "nh-clean.service" ];
        before = [ "nh-clean.service" ];
      };
    };
}
