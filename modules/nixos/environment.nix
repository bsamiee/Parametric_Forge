{
  flake.modules.nixos.base = {

    # --- [ZSH] --------------------------------------------------------------------------

    programs.zsh = {
      enable = true;
      enableLsColors = false;
    };

    # --- [ENVIRONMENT] ------------------------------------------------------------------

    # Base turns zsh enableCompletion off, which on NixOS also drops this link
    environment.pathsToLink = [ "/share/zsh" ];
    environment.localBinInPath = true;
  };
}
