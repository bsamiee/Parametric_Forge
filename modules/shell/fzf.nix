{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshCompiled,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;

      # --- [FD] -------------------------------------------------------------------------

      fd = "${lib.getExe config.programs.fd.package} --hidden${
        lib.optionalString (!pkgs.stdenv.hostPlatform.isDarwin) " --follow"
      }";
      fdFiles = "${fd} --type f";
      fdDirs = "${fd} --type d";

      # --- [PATH_WIDGET_OPTIONS] --------------------------------------------------------

      pathWidgetOptions = [
        "--popup=center,80%,80%,border-native"
        "--filepath-word"
      ];

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------

      fzfShare = zshCompiled {
        src = "${config.programs.fzf.package}/share/fzf";
        postCopy = ''
          substituteInPlace "$out/key-bindings.zsh" \
            --replace-fail "bindkey -M emacs '^T' fzf-file-widget" "bindkey -M emacs '^[f' fzf-file-widget" \
            --replace-fail "bindkey -M vicmd '^T' fzf-file-widget" "" \
            --replace-fail "bindkey -M viins '^T' fzf-file-widget" ""
        '';
      };
    in
    {

      # --- [FZF] ------------------------------------------------------------------------

      programs.fzf = {
        enable = true;
        colors =
          theme.hexOf {
            fg = roles.text.primary;
            "fg+" = roles.text.inverse;
            bg = roles.surface.base;
            "bg+" = roles.focus.active;
            selected-fg = roles.text.inverse;
            selected-bg = roles.focus.active;
            hl = roles.state.success;
            info = roles.text.muted;
            marker = roles.text.inverse;
            prompt = roles.accent.secondary;
            spinner = roles.state.success;
            pointer = roles.text.inverse;
            header = roles.text.muted;
            gutter = roles.surface.base;
            border = roles.accent.primary;
            separator = roles.accent.tertiary;
            scrollbar = roles.accent.tertiary;
            label = roles.accent.secondary;
            query = roles.text.primary;
          }
          // {
            "hl+" = "${roles.text.inverse.hex}:bold:underline";
            selected-hl = "${roles.text.inverse.hex}:bold:underline";
          };
        defaultCommand = fdFiles;
        defaultOptions = [
          "--border=sharp"
          "--prompt='❯ '"
          "--marker='✓'"
          "--pointer='❯'"
          "--info=right"
          "--highlight-line"
          "--height=80%"
          "--layout=reverse"
          "--preview-window='right,50%,border-bold,<40(up,40%,border-bold)'"
          "--bind=ctrl-k:preview-page-up"
          "--bind=ctrl-j:preview-page-down"
        ];
        fileWidget = {
          command = fdFiles;
          options = pathWidgetOptions ++ [
            "--border-label='[FILES]'"
            "--preview='${lib.getExe pkgs.wrapped.bat} --color=always --style=numbers --line-range=:500 -- {}'"
          ];
        };
        changeDirWidget = {
          command = fdDirs;
          options = pathWidgetOptions ++ [
            "--border-label='[DIRECTORIES]'"
            "--preview='${lib.getExe pkgs.wrapped.eza} --tree --level=2 --all --git-ignore --color=always --icons=always -- {}'"
          ];
        };
        historyWidget.command = "";
      };

      # --- [DEFERRED_INIT] --------------------------------------------------------------

      local.zsh.deferred.fzf = lib.hm.dag.entryAfter [ "compinit" ] ''
        [[ ! -o zle || ! -t 0 ]] || {
          source ${fzfShare}/key-bindings.zsh
          source ${fzfShare}/completion.zsh
          _fzf_compgen_path() { ${fd} -- . "$1" }
          _fzf_compgen_dir() { ${fdDirs} -- . "$1" }
        }
      '';
    };
}
