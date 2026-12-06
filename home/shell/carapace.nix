{
  config,
  lib,
  pkgs,
  zshCompiled,
  ...
}:
let
  carapace = lib.getExe config.programs.carapace.finalPackage;
  carapaceEnv = lib.filterAttrs (
    name: _: lib.hasPrefix "CARAPACE_" name
  ) config.home.sessionVariables;
in
{
  programs.carapace = {
    enable = true;
    enableZshIntegration = false;
    package = pkgs.carapace-current;
  };

  home.sessionVariables.CARAPACE_MATCH = "1";

  # --- [ZSH_INIT]
  programs.zsh.initContent = ''
    source ${
      zshCompiled (
        pkgs.runCommand "carapace-init" carapaceEnv
          "mkdir $out && XDG_CONFIG_HOME=$HOME PATH=$HOME/carapace/bin:$PATH ${carapace} _carapace zsh > $out/init.zsh"
      )
    }/init.zsh
  '';
}
