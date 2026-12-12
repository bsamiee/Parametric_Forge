{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.tmux =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    {
      package = lib.mkDefault (pkgFor "tmux");
      flags."-f" = pkgs.writeText "tmux.conf" ''
        set -s escape-time 0
        set -s extended-keys on
        set -s focus-events on
        set -s theme terminal
        set -g history-limit 100000
        set -g status off
        set -g window-size manual
        set -g remain-on-exit on
        set -g allow-passthrough on
        set -gw pane-scrollbars auto-hide
        run-shell -C '#{V/g:#{?#{m:ZELLIJ*,#{environ_name}},set-environment -gu #{q/a:environ_name} ; ,}}'
        bind-key -N 'Kill the current pane' x kill-pane
        bind-key -N 'Kill the current window' '&' kill-window
        bind-key s choose-tree -Zsy
        bind-key w choose-tree -Zwy
        bind-key D choose-client -Zy
        bind-key '=' choose-buffer -Zy
      '';
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.tmux ];
    };
}
