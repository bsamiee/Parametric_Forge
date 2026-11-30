{pkgs, ...}: {
  home.packages = [pkgs.tmux];
  xdg.configFile."tmux/tmux.conf".text = ''
    set -s escape-time 0
    set -s extended-keys on
    set -g history-limit 100000
    set -g status off
    set -g window-size manual
    set -g remain-on-exit on
    set-environment -gu ZELLIJ
    set-environment -gu ZELLIJ_PANE_ID
    set-environment -gu ZELLIJ_SESSION_ID
    set-environment -gu ZELLIJ_SESSION_NAME
  '';
}
