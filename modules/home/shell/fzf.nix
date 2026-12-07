{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      zshCompiled,
      zshOrder,
      ...
    }:
    let
      inherit (config.local.theme) projections;

      # --- [FZF] ------------------------------------------------------------------------
      fd = "fd --hidden --follow";
      fdFiles = "${fd} --type f";
      fdDirs = "${fd} --type d";
      fzfShare = zshCompiled "${config.programs.fzf.package}/share/fzf";
    in
    {
      programs = {
        fzf = {
          enable = true;
          colors = projections.fzfColors;
          defaultCommand = fdFiles;
          defaultOptions = [
            "--border=sharp"
            "--prompt='❯ '"
            "--marker='✓'"
            "--pointer='❯'"
            "--scrollbar=│"
            "--info=right"
            "--highlight-line"
            "--height=80%"
            "--layout=reverse"
            "--preview-window=border-bold"
            "--bind=ctrl-k:preview-page-up"
            "--bind=ctrl-j:preview-page-down"
          ];
          fileWidget = {
            command = fdFiles;
            options = [
              "--border-label='[FILES]'"
              "--preview='bat --color=always --style=numbers --line-range=:500 {}'"
            ];
          };
          changeDirWidget = {
            command = fdDirs;
            options = [
              "--border-label='[DIRECTORIES]'"
              "--preview='eza --tree --level=2 --all --git-ignore --group-directories-first --color=always --icons=always {}'"
            ];
          };
          historyWidget.command = "";
        };

        # --- [ZSH_INIT] -----------------------------------------------------------------
        zsh.initContent = lib.mkMerge [
          (lib.mkOrder zshOrder.fzf ''
            if [[ -o zle && -t 0 ]]; then
              source ${fzfShare}/key-bindings.zsh
              source ${fzfShare}/completion.zsh
            fi

            _fzf_compgen_path() {
              ${fd} . "$1"
            }

            _fzf_compgen_dir() {
              ${fdDirs} . "$1"
            }
          '')

          (lib.mkOrder zshOrder.fzfBindings ''
            (( $+widgets[fzf-file-widget] )) && bindkey -M emacs '^[f' fzf-file-widget
          '')
        ];
      };
    };
}
