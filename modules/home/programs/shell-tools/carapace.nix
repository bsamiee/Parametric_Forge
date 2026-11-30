{pkgs, ...}: {
  programs.carapace = {
    enable = true;
    package = pkgs.carapace-current;
  };

  home.sessionVariables.CARAPACE_MATCH = "1";
}
