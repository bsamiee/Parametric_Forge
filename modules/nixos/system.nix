{
  flake.modules.nixos.base = {

    # --- [MEMORY_AND_LOGS] --------------------------------------------------------------

    services = {
      earlyoom.enable = true;
      journald.settings.Journal = {
        SystemMaxUse = "500M";
        RuntimeMaxUse = "100M";
        MaxRetentionSec = "1month";
      };
    };
    zramSwap.enable = true;

    # --- [FHS_COMPAT] -------------------------------------------------------------------

    services.envfs.enable = true;
    programs.nix-ld.enable = true;

    # --- [SHELL] ------------------------------------------------------------------------

    programs.zsh = {
      enable = true;
      enableLsColors = false;
    };
    environment.localBinInPath = true;

    # --- [DOCUMENTATION] ----------------------------------------------------------------

    documentation.nixos.enable = false;
  };
}
