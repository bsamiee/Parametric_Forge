{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      zshInit,
      zshOrder,
      zshTermGuard,
      ...
    }:
    let
      inherit (config.local) host theme;
      inherit (theme) roles palette;

      # --- [PALETTE] --------------------------------------------------------------------

      colors = lib.mapAttrs (_: c: c.hex) {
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

      # --- [SYMBOLS] --------------------------------------------------------------------

      pointer = {
        insert = "❯";
        normal = "❮";
      };
      marks = lib.mapAttrs (
        _: r:
        r.ascii
        |> lib.removeSuffix "]"
        |> lib.removePrefix "["
        |> lib.escape [ "$" ]
      ) roles.git;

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

      # --- [STARSHIP] -------------------------------------------------------------------

      home.sessionVariables.STARSHIP_LOG = "error";

      programs.starship = {
        enable = true;
        validateFiles.config = true;

        settings = {
          palette = theme.name;
          continuation_prompt = "[${pointer.insert}](muted) ";
          format = lib.concatStrings [
            "$username"
            "$hostname"
            "$container"
            "$directory"
            "$vcs"
            "$fill"
            "$nix_shell"
            "$rust"
            "$cpp"
            "$zig"
            "$python"
            "$nodejs"
            "$dotnet"
            "$jobs"
            "$cmd_duration"
            "$status"
            "$line_break"
            "$character"
          ];

          palettes.${theme.name} = colors;

          fill.symbol = " ";

          character = {
            success_symbol = "[${pointer.insert}](bold success)";
            error_symbol = "[${pointer.insert}](bold danger)";
            vimcmd_symbol = "[${pointer.normal}](bold success)";
          };

          username = {
            style_user = "primary";
            style_root = "bold danger";
            format = "[$user]($style) ";
          };

          hostname = {
            ssh_symbol = "󰣀 ";
            style = "bold warning";
            format = "[$ssh_symbol$hostname]($style) ";
          };

          container = {
            symbol = " ";
            style = "bold structural";
            format = "[$symbol$name]($style) ";
          };

          directory = {
            truncation_symbol = "/";
            read_only = " 󰌾";
            read_only_style = "danger";
            style = "accent";
            before_repo_root_style = "muted";
            repo_root_style = "bold accent";
            substitutions = [
              {
                from = "^~/${lib.escapeRegex (lib.removePrefix "${config.home.homeDirectory}/" host.devRoot)}(/|$)";
                to = " $1";
                regex = true;
              }
            ];
          };

          vcs.order = [ "git" ];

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
            conflicted = "[${marks.conflict}$count ](bold ${roles.git.conflict.color.hex})";
            diverged = "[${marks.ahead}$ahead_count ${marks.behind}$behind_count ](${roles.git.diverged.color.hex})";
          }
          // lib.mapAttrs (_: role: "[${marks.${role}}$count ](${roles.git.${role}.color.hex})") {
            stashed = "stashed";
            deleted = "deleted";
            renamed = "renamed";
            modified = "modified";
            typechanged = "typechange";
            staged = "staged";
            untracked = "untracked";
            ahead = "ahead";
            behind = "behind";
          };

          nix_shell = {
            symbol = "󱄅 ";
            style = "structural";
            format = "[$symbol$state( $name)]($style) ";
          };

          rust = {
            symbol = " ";
            style = "attention";
            format = "[$symbol]($style)[($version)](subtle) ";
            detect_files = [
              "Cargo.toml"
              "rust-toolchain"
              "rust-toolchain.toml"
            ];
          };

          cpp = {
            disabled = false;
            style = "attention";
            version_format = "v\${major}.\${minor}";
            format = "[$symbol]($style)[($version(-$name))](subtle) ";
          };

          zig = {
            symbol = "Zig ";
            style = "syntax";
            format = "[$symbol]($style)[($version)](subtle) ";
            detect_files = [ "build.zig.zon" ];
          };

          python = {
            symbol = "󰌠 ";
            style = "syntax";
            version_format = "v\${major}.\${minor}";
            format = "[$symbol]($style)[($version)](subtle)[( \\($virtualenv\\))](subtle) ";
            detect_folders = [
              "__pycache__"
              ".venv"
              "venv"
            ];
            generic_venv_names = [
              ".venv"
              "venv"
            ];
          };

          nodejs = {
            symbol = "󰎙 ";
            style = "success";
            not_capable_style = "danger";
            format = "[$symbol]($style)[($version)](subtle)( [requires $engines_version](danger)) ";
          };

          dotnet = {
            symbol = " ";
            style = "structural";
            version_format = "v\${major}";
            format = "[$symbol]($style)[($version)( $tfm)](subtle) ";
            detect_files = [
              "global.json"
              "project.json"
              "Directory.Build.props"
              "Directory.Build.targets"
              "Packages.props"
              "Directory.Packages.props"
            ];
          };

          jobs = {
            symbol = " ";
            style = "accent";
            number_threshold = 1;
          };

          cmd_duration = {
            style = "warning";
            format = "[󱎫 $duration]($style) ";
          };

          status = {
            disabled = false;
            symbol = " ";
            style = "bold danger";
            pipestatus = true;
            pipestatus_format = "[\\[$symbol$pipestatus\\]]($style) ";
            pipestatus_segment_format = "[$status]($style)";
            format = "[\\[$symbol$status( $common_meaning)( $signal_name)\\]]($style) ";
          };
        };
      };

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh.initContent = lib.mkMerge [
        (lib.mkOrder zshOrder.starship ''
          if ${zshTermGuard}; then
            source ${starshipInit}/init.zsh
            RPROMPT=
          fi
        '')

        (lib.mkOrder zshOrder.transientPrompt ''
          # --- [TRANSIENT_PROMPT]
          if ${zshTermGuard}; then
            TRAPINT() { _transient-prompt-apply; return $(( 128 + $1 )) }
            _transient-prompt-apply() {
              zle || return 0
              local pointer=${pointer.insert} color='${colors.success}'
              if [[ $KEYMAP == vicmd ]]; then
                pointer=${pointer.normal}
              elif (( ''${STARSHIP_CMD_STATUS:-0} )); then
                color='${colors.danger}'
              fi
              local PROMPT="%F{${colors.muted}}%D{%H:%M}%f %B%F{$color}$pointer%f%b "
              zle .reset-prompt
            }
            autoload -Uz add-zle-hook-widget
            add-zle-hook-widget zle-line-finish _transient-prompt-apply
          fi
        '')
      ];
    };
}
