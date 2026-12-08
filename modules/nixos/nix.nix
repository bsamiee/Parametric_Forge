{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local.host) builder;

      # --- [SCHEDULE] -------------------------------------------------------------------

      at =
        let
          inherit (config.local.nix) maintenanceTime;
          pad2 = lib.fixedWidthNumber 2;
        in
        "${pad2 maintenanceTime.hour}:${pad2 maintenanceTime.minute}";
    in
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
        # NixOS adds kvm and nixos-test without probing /dev/kvm, so a builder row states the host's real features,
        # and uid-range returns since the explicit list drops the one Nix adds for auto-allocate-uids
        system-features =
          if builder != null then lib.mkForce (builder.features ++ [ "uid-range" ]) else [ "uid-range" ];
        max-jobs = lib.mkIf (builder != null) builder.maxJobs;
      };
      nix.buildLogRetention = "30d";
      # Upstream nix-daemon.service sets an empty Delegate=, and use-cgroups needs it true
      systemd.services.nix-daemon.serviceConfig.Delegate = true;

      # --- [GARBAGE_COLLECTION] ---------------------------------------------------------

      services.angrr = {
        enable = true;
        settings = config.local.nix.angrrPolicy;
      };
      programs.nh.clean = {
        enable = true;
        dates = at;
      };
      # An idle-priority timer deduplicates the store in place of auto-optimise-store, which hashes inside every build
      nix.optimise = {
        automatic = true;
        dates = [ at ];
        randomizedDelaySec = "30min";
      };
      systemd.services.angrr = {
        wantedBy = [ "nh-clean.service" ];
        before = [ "nh-clean.service" ];
      };
    };
}
