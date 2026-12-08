{
  flake.modules.homeManager.base =
    { lib, pkgs, ... }:
    {

      # --- [TMUX] -----------------------------------------------------------------------

      home.packages = [ pkgs.tmux ];
      xdg.configFile."tmux/tmux.conf".text =
        let
          tmux = lib.getExe pkgs.tmux;
        in
        ''
          set -s escape-time 0
          set -s extended-keys on
          set -g history-limit 100000
          set -g status off
          set -g window-size manual
          set -g remain-on-exit on
          run-shell '${tmux} show-environment -g | while IFS== read -r name _; do case $name in ZELLIJ*) ${tmux} set-environment -gu "$name" ;; esac; done'
        '';
    };
}
