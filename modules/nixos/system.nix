{
  flake.modules.nixos.base = {

    # --- [MEMORY] -----------------------------------------------------------------------

    services.earlyoom.enable = true;
    # earlyoom owns OOM kills by oom_score, and oomd manages no slices here
    systemd.oomd.enable = false;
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
    # Base turns zsh enableCompletion off, which on NixOS also drops this link
    environment.pathsToLink = [ "/share/zsh" ];
    environment.localBinInPath = true;

    # --- [DOCUMENTATION] ----------------------------------------------------------------

    documentation.nixos.enable = false;
  };
}
