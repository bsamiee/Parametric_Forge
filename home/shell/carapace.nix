{
  config,
  lib,
  pkgs,
  zshInit,
  zshOrder,
  ...
}:
let
  carapace = lib.getExe config.programs.carapace.finalPackage;
  carapaceInit = zshInit "carapace-init" { } ''
    XDG_CONFIG_HOME=$HOME PATH=$HOME/carapace/bin:$PATH ${carapace} _carapace zsh | awk '
      /^compdef _carapace_completer / {
        found = 1
        printf "_comps+=("
        for (i = 3; i <= NF; i++) printf "%s%s _carapace_completer", (i > 3 ? " " : ""), $i
        printf ")\n"
        next
      }
      { print }
      END { if (!found) exit 1 }
    ' > $out/init.zsh
  '';
in
{
  programs.carapace = {
    enable = true;
    package = pkgs.local.carapace;
    environment.CARAPACE_MATCH = true;
  };

  # --- [ZSH_INIT]
  programs.zsh.initContent = lib.mkOrder zshOrder.carapace ''
    source ${carapaceInit}/init.zsh
  '';
}
