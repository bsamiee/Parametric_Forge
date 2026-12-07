{
  flake.modules.nixos.base = {
    # --- [MEMORY_AND_LOGS] --------------------------------------------------------------
    services = {
      earlyoom.enable = true;
      envfs.enable = true;
      journald.settings.Journal = {
        SystemMaxUse = "500M";
        RuntimeMaxUse = "100M";
        MaxRetentionSec = "1month";
      };
    };
    zramSwap.enable = true;
    documentation.nixos.enable = false;

    # --- [COMPAT_AND_SHELL] -------------------------------------------------------------
    programs = {
      nix-ld.enable = true;
      zsh = {
        enable = true;
        enableLsColors = false;
      };
    };
    environment.localBinInPath = true;
  };
}
