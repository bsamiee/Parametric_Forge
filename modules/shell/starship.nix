{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgFor,
      zshInit,
      zshOrder,
      zshTermGuard,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
      pointer = "❯";
      mark = "%F{\${\${\${\${STARSHIP_CMD_STATUS:-0}:#0}:+${colors.danger}}:-${colors.success}}}${pointer}";
      colors = theme.hexOf {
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
        syntax = theme.palette.yellow;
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
        package = pkgFor "starship";
        validateFiles.config = true;
        settings = {
          palette = theme.name;
          palettes.${theme.name} = colors;
          continuation_prompt = "[${pointer}](muted) ";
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
          fill.symbol = " ";
          character = {
            success_symbol = "[${pointer}](bold success)";
            error_symbol = "[${pointer}](bold danger)";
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
            symbol = " ";
            style = "bold structural";
            format = "[$symbol$name]($style) ";
          };
          directory = {
            truncation_symbol = "/";
            read_only = " 󰌾";
            read_only_style = "danger";
            style = "accent";
            before_repo_root_style = "muted";
            repo_root_style = "bold accent";
            substitutions = [
              {
                from = "^~/${lib.escapeRegex (baseNameOf config.local.host.devRoot)}(/|$)";
                to = " $1";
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
            symbol = " ";
            style = "attention";
            format = "[$symbol]($style)[($version)](subtle) ";
            detect_extensions = [ ];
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
            detect_extensions = [ ];
            detect_files = [
              "CMakeLists.txt"
              "CMakePresets.json"
              "compile_commands.json"
            ];
          };
          zig = {
            symbol = "Zig ";
            style = "syntax";
            format = "[$symbol]($style)[($version)](subtle) ";
            detect_extensions = [ ];
            detect_files = [ "build.zig.zon" ];
          };
          python = {
            symbol = "󰌠 ";
            style = "syntax";
            version_format = "v\${major}.\${minor}";
            format = "[$symbol]($style)[($version)](subtle)[( \\($virtualenv\\))](subtle) ";
            detect_extensions = [ ];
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
            detect_extensions = [ ];
          };
          dotnet = {
            symbol = " ";
            style = "structural";
            version_format = "v\${major}";
            format = "[$symbol]($style)[($version)( $tfm)](subtle) ";
            detect_extensions = [ ];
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
            symbol = " ";
            style = "accent";
            number_threshold = 1;
          };
          cmd_duration = {
            style = "warning";
            format = "[󱎫 $duration]($style) ";
          };
          status = {
            disabled = false;
            symbol = " ";
            style = "bold danger";
            pipestatus = true;
            pipestatus_format = "[\\[$symbol$pipestatus\\]]($style) ";
            pipestatus_segment_format = "[$status]($style)";
            format = "[\\[$symbol$status( $common_meaning)( $signal_name)\\]]($style) ";
          };
        };
      };

      # --- [ZSH_INIT] -------------------------------------------------------------------

      # Async render: placeholder keeps the final layout until starship answers, TRAPINT covers reads that skip zle-line-finish
      programs.zsh.initContent = lib.mkOrder zshOrder.starship ''
        ${zshTermGuard} && {
          source ${starshipInit}/init.zsh
          PROMPT='${"$"}{_starship_prompt}'
          RPROMPT=
          typeset -gi _starship_fd=0
          typeset -g _starship_prompt=
          _starship_async_cancel() {
            (( ! _starship_fd )) || {
              zle -F "$_starship_fd"
              exec {_starship_fd}<&-
              _starship_fd=0
            }
          }
          _starship_async_cb() {
            local output
            (( _starship_fd == $1 )) || return 0
            IFS= read -r -d "" -u "$1" output
            _starship_async_cancel
            [[ -n $output ]] && _starship_prompt=$output && zle && zle .reset-prompt
          }
          _starship_async_render() {
            _starship_async_cancel
            _starship_prompt="%F{${colors.accent}}%~%f"$'\n'"%B${mark}%f%b "
            exec {_starship_fd}< <(exec ${starship} prompt \
              --terminal-width="$COLUMNS" --keymap="''${KEYMAP:-}" \
              --status="''${STARSHIP_CMD_STATUS:-}" --pipestatus="''${STARSHIP_PIPE_STATUS[*]:-}" \
              --cmd-duration="''${STARSHIP_DURATION:-}" --jobs="$STARSHIP_JOBS_COUNT" 2>/dev/null) || return 0
            zle -F "$_starship_fd" _starship_async_cb || {
              exec {_starship_fd}<&-
              _starship_fd=0
            }
          }
          _transient-prompt-apply() {
            zle || return 0
            local PROMPT="%F{${colors.muted}}%D{%H:%M}%f %B${mark}%f%b "
            zle .reset-prompt
          }
          TRAPINT() { _transient-prompt-apply; return $(( 128 + $1 )) }
          add-zsh-hook precmd _starship_async_render
          add-zsh-hook preexec _starship_async_cancel
          autoload -Uz add-zle-hook-widget
          add-zle-hook-widget zle-line-finish _starship_async_cancel
          add-zle-hook-widget zle-line-finish _transient-prompt-apply
        }
      '';
    };
}
