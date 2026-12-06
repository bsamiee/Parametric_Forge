{
  config,
  lib,
  pkgs,
  zshCompiled,
  ...
}:
let
  carapace = lib.getExe config.programs.carapace.finalPackage;
in
{
  programs.carapace = {
    enable = true;
    enableZshIntegration = false;
    package = pkgs.local.carapace;
    environment.CARAPACE_MATCH = true;
  };

  # --- [ZSH_INIT]
  programs.zsh.initContent = ''
    source ${
      zshCompiled (
        pkgs.runCommand "carapace-init" { } ''
          mkdir $out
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
        ''
      )
    }/init.zsh
  '';
}
