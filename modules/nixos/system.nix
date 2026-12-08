{
  flake.modules.nixos.base = {

    # --- [MEMORY] -----------------------------------------------------------------------

    services = {
      earlyoom.enable = true;
    };
    zramSwap.enable = true;

    # --- [JOURNAL] ----------------------------------------------------------------------

    services.journald.settings.Journal = {
      SystemMaxUse = "500M";
      RuntimeMaxUse = "100M";
      MaxRetentionSec = "1month";
    };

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
