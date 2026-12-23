{
  flake.modules.homeManager.base = {

    # --- [TMUX] -------------------------------------------------------------------------

    programs.tmux = {
      enable = true;
      clock24 = true;
      disableConfirmationPrompt = true;
      escapeTime = 0;
      focusEvents = true;
      historyLimit = 100000;
      mouse = true;
      terminal = "tmux-256color";
      extraConfig = ''
        set -s extended-keys on
        set -s theme terminal
        set -g status off
        set -g window-size manual
        set -g remain-on-exit on
        set -g allow-passthrough on
        set -gw pane-scrollbars auto-hide
        run-shell -C '#{V/g:#{?#{m:ZELLIJ*,#{environ_name}},set-environment -gu #{q/a:environ_name} ; ,}}'
        bind-key s choose-tree -Zsy
        bind-key w choose-tree -Zwy
        bind-key D choose-client -Zy
        bind-key '=' choose-buffer -Zy
      '';
    };
  };
}
