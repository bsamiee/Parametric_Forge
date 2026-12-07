{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      zshInit,
      zshOrder,
      ...
    }:
    let
      inherit (config.local) host theme;
      inherit (theme)
        roles
        palette
        icons
        ;

      # --- [SYMBOLS] --------------------------------------------------------------------
      glyph = lib.mapAttrs (_: c: builtins.fromJSON ''"\u${c}"'') {
        ellipsis = "EA7C";
        github = "EA84";
        dotnet = "E77F";
        rust = "E7A8";
      };
      m = lib.mapAttrs (
        _: r:
        r.ascii
        |> lib.removeSuffix "]"
        |> lib.removePrefix "["
        |> lib.escape [ "$" ]
      ) roles.git;
      devRel = lib.removePrefix "${config.home.homeDirectory}/" host.devRoot;

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------
      starship = lib.getExe config.programs.starship.package;
      starshipInit =
        zshInit "starship-init"
          {
            STARSHIP_CONFIG = config.home.file.${config.programs.starship.configPath}.source;
            STARSHIP_SHELL = "zsh";
          }
          ''
            export STARSHIP_CACHE=$TMPDIR
            ${starship} init zsh > $out/init.zsh
            substituteInPlace $out/init.zsh --replace-fail \
              'PROMPT2="$(${starship} prompt --continuation)"' \
              "PROMPT2=$(printf %q "$(${starship} prompt --continuation)")"
          '';
    in
    {
      home.sessionVariables.STARSHIP_LOG = "error";

      programs = {
        # --- [ZSH_INIT] -----------------------------------------------------------------
        zsh.initContent = lib.mkMerge [
          (lib.mkOrder zshOrder.starship ''
            if [[ "$TERM" != "dumb" && "$TERM" != "linux" ]]; then
              source ${starshipInit}/init.zsh
            fi
          '')

          (lib.mkOrder zshOrder.transientPrompt ''
            # --- [TRANSIENT_PROMPT]
            if [[ $PROMPT == *starship* ]]; then
              autoload -Uz add-zsh-hook add-zle-hook-widget
              typeset -gi _transient_prompt_status=0
              TRAPINT() { _transient-prompt-apply; return $(( 128 + $1 )) }
              _transient-prompt-save() {
                _transient_prompt_status=''${STARSHIP_CMD_STATUS:-0}
              }
              _transient-prompt-apply() {
                if zle; then
                  local pointer=❯ pointer_color
                  if [[ $KEYMAP == vicmd ]]; then
                    pointer=❮
                    pointer_color="${roles.state.success.hex}"
                  elif (( _transient_prompt_status == 0 )); then
                    pointer_color="${roles.state.success.hex}"
                  else
                    pointer_color="${roles.state.danger.hex}"
                  fi
                  local PROMPT="%F{${roles.text.muted.hex}}%D{%H:%M}%f %B%F{''${pointer_color}}''${pointer}%f%b "
                  zle .reset-prompt
                fi
              }
              add-zsh-hook precmd _transient-prompt-save
              add-zle-hook-widget zle-line-finish _transient-prompt-apply
            fi
          '')
        ];

        # --- [STARSHIP] -----------------------------------------------------------------
        starship = {
          enable = true;
          validateFiles.config = true;

          settings = {
            palette = theme.name;
            continuation_prompt = "[❯](muted) ";
            format = lib.concatStrings [
              "$username"
              "$hostname"
              "$container"
              "$directory"
              "$vcs"
              "$fill"
              "$nix_shell"
              "$rust"
              "$python"
              "$nodejs"
              "$dotnet"
              "$jobs"
              "$cmd_duration"
              "$status"
              "$line_break"
              "$character"
            ];

            palettes.${theme.name} = lib.mapAttrs (_: c: c.hex) {
              primary = roles.text.primary;
              subtle = roles.text.subtle;
              muted = roles.text.muted;
              accent = roles.accent.primary;
              accent2 = roles.accent.secondary;
              structural = roles.accent.structural;
              success = roles.state.success;
              warning = roles.state.warning;
              attention = roles.state.attention;
              danger = roles.state.danger;
              info = roles.state.info;
              syntax = palette.yellow;
            };

            fill.symbol = " ";

            character = {
              success_symbol = "[❯](bold success)";
              error_symbol = "[❯](bold danger)";
              vimcmd_symbol = "[❮](bold success)";
              vimcmd_visual_symbol = "[❮](bold syntax)";
              vimcmd_replace_symbol = "[❮](bold accent2)";
              vimcmd_replace_one_symbol = "[❮](bold accent2)";
            };

            username = {
              style_user = "primary";
              style_root = "bold danger";
              format = "[$user]($style) ";
            };

            hostname = {
              ssh_symbol = "${icons.process.ssh} ";
              style = "bold warning";
              format = "[$ssh_symbol$hostname]($style) ";
            };

            container = {
              symbol = "${icons.process.container} ";
              style = "bold structural";
              format = "[$symbol$name]($style) ";
            };

            directory = {
              truncation_symbol = "${glyph.ellipsis}/";
              read_only = " 󰌾";
              read_only_style = "danger";
              style = "accent";
              before_repo_root_style = "muted";
              repo_root_style = "bold accent";
              substitutions."~/${devRel}" = "${glyph.github} ";
            };

            vcs = {
              order = [ "git" ];
              git_modules = "$git_branch$git_commit$git_state$git_status";
            };

            git_branch = {
              style = "bold accent2";
              truncation_length = 24;
              truncation_symbol = "..";
              only_attached = true;
              format = "[$branch]($style) ";
            };

            git_commit = {
              tag_disabled = false;
              tag_symbol = " #";
              style = "bold attention";
              format = "[@$hash$tag]($style) ";
            };

            git_state.style = "attention";

            git_status = {
              ignore_submodules = true;
              use_git_executable = true;
              format = "([\\[ ](muted)$all_status$ahead_behind[\\]](muted) )";
              conflicted = "[${m.conflict}$count ](bold accent2)";
              stashed = "[${m.stashed}$count ](muted)";
              deleted = "[${m.deleted}$count ](danger)";
              renamed = "[${m.renamed}$count ](structural)";
              modified = "[${m.modified}$count ](info)";
              typechanged = "[${m.typechange}$count ](info)";
              staged = "[${m.staged}$count ](success)";
              untracked = "[${m.untracked}$count ](success)";
              ahead = "[${m.ahead}$count ](accent)";
              behind = "[${m.behind}$count ](accent)";
              diverged = "[${m.ahead}$ahead_count ${m.behind}$behind_count ](accent)";
            };

            nix_shell = {
              symbol = "${icons.process.nix} ";
              style = "structural";
              format = "[$symbol$state( $name)]($style) ";
            };

            rust = {
              symbol = "${glyph.rust} ";
              style = "attention";
              version_format = "v\${major}.\${minor}";
              format = "[$symbol]($style)[($version)](subtle) ";
            };

            python = {
              symbol = "${icons.process.python} ";
              style = "syntax";
              version_format = "v\${major}.\${minor}";
              format = "[$symbol]($style)[($version)](subtle)[( \\($virtualenv\\))](subtle) ";
              detect_extensions = [ "py" ];
              detect_files = [
                ".python-version"
                "Pipfile"
                "pyproject.toml"
                "requirements.txt"
              ];
              detect_folders = [
                "__pycache__"
                ".venv"
                "venv"
              ];
            };

            nodejs = {
              symbol = "${icons.process.node} ";
              style = "success";
              not_capable_style = "danger";
              version_format = "v\${major}";
              format = "[$symbol]($style)[($version)](subtle) ";
            };

            dotnet = {
              symbol = "${glyph.dotnet} ";
              style = "structural";
              version_format = "v\${major}";
              format = "[$symbol]($style)[($version)](subtle) ";
            };

            jobs = {
              symbol = "${icons.alphabet.running.glyph} ";
              style = "accent";
              number_threshold = 1;
            };

            cmd_duration = {
              style = "warning";
              format = "[󱎫 $duration]($style) ";
            };

            status = {
              disabled = false;
              symbol = "${icons.alphabet.failure.glyph} ";
              style = "bold danger";
              pipestatus = true;
              pipestatus_format = "[\\[$symbol$pipestatus\\]]($style) ";
              pipestatus_segment_format = "[$status]($style)";
              format = "[\\[$symbol$status( $common_meaning)( $signal_name)\\]]($style) ";
            };
          };
        };
      };
    };
}
