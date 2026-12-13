{ lib, ... }:
let

  # --- [SYMBOLS] ------------------------------------------------------------------------

  pointer = {
    insert = "❯";
    normal = "❮";
  };

  # --- [SETTINGS] -----------------------------------------------------------------------

  colorsOf =
    theme:
    let
      inherit (theme) palette roles;
    in
    theme.hexOf {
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

  starshipSettingsOf =
    devDir: theme:
    let
      inherit (theme) roles;
      marks = lib.mapAttrs (
        _: r:
        r.ascii
        |> lib.removeSuffix "]"
        |> lib.removePrefix "["
        |> lib.escape [ "$" ]
      ) roles.git;
    in
    {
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

      palettes.${theme.name} = colorsOf theme;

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
            from = "^~/${lib.escapeRegex devDir}(/|$)";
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
        symbol = " ";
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
in
{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.starship =
    {
      config,
      formatFile,
      lib,
      pkgFor,
      pkgs,
      theme,
      ...
    }:
    let
      cfgFile = formatFile "toml" pkgs "starship.toml" (starshipSettingsOf config.devDir theme);
    in
    {
      options.devDir = lib.mkOption {
        type = lib.types.str;
        default = "dev";
      };
      config = {
        package = lib.mkDefault (pkgFor "starship");
        envDefault = {
          STARSHIP_CONFIG = cfgFile;
          STARSHIP_LOG = "error";
        };
        buildCommand.validateConfig = ''
          ${lib.getExe pkgs.buildPackages.check-jsonschema} --force-filetype=toml \
            --schemafile ${lib.escapeShellArg "${config.package.jsonschema.config}"} \
            ${cfgFile}
        '';
        passthru.config = cfgFile;
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshInit,
      zshOrder,
      zshTermGuard,
      ...
    }:
    let
      colors = colorsOf config.local.theme;

      # --- [ZSH_INIT_SCRIPT]

      starshipPkg = pkgs.wrapped.starship.wrap {
        devDir = lib.mkDefault (baseNameOf config.local.host.devRoot);
      };
      starship = lib.getExe starshipPkg;
      starshipInit =
        zshInit "starship-init"
          {
            STARSHIP_CONFIG = starshipPkg.config;
            STARSHIP_SHELL = "zsh";
          }
          ''
            export STARSHIP_CACHE=$TMPDIR
            PATH="${starshipPkg}/bin:$PATH" ${starship} init zsh > $out/init.zsh
            substituteInPlace $out/init.zsh --replace-fail \
              'PROMPT2="$(${starship} prompt --continuation)"' \
              "PROMPT2=$(printf %q "$(${starship} prompt --continuation)")"
          '';
    in
    {

      # --- [PACKAGES]

      home.packages = [ starshipPkg ];

      # --- [ZSH_INIT]

      programs.zsh.initContent = lib.mkOrder zshOrder.starship ''
        if ${zshTermGuard} && zmodload -F zsh/system b:sysread; then
          source ${starshipInit}/init.zsh
          PROMPT='${"$"}{_starship_prompt}'
          RPROMPT=
          typeset -gi _starship_fd=0
          typeset -g _starship_prompt= _starship_output=
          _starship_glyphs() {
            _c='${colors.success}' _p='${pointer.insert}'
            case ''${KEYMAP-}:''${STARSHIP_CMD_STATUS:-0} in
              vicmd:*) _p='${pointer.normal}' ;;
              *:0) ;;
              *) _c='${colors.danger}' ;;
            esac
          }
          _starship_async_cancel() {
            (( ! _starship_fd )) || {
              zle -F "$_starship_fd"
              exec {_starship_fd}<&-
              _starship_fd=0
            }
          }
          _starship_async_cb() {
            local fd=$1 chunk code
            (( _starship_fd == fd )) || return 0
            while true; do
              sysread -t 0 -i "$fd" chunk || { code=$?; break; }
              _starship_output+=$chunk
            done
            (( code != 4 )) || return 0
            _starship_async_cancel
            (( code == 5 )) && [[ -n $_starship_output ]] || return 0
            _starship_prompt=$_starship_output
            zle && zle .reset-prompt
          }
          _starship_async_render() {
            _starship_async_cancel
            _starship_output=
            local _c _p
            _starship_glyphs
            _starship_prompt="%F{${colors.accent}}%~%f"$'\n'"%B%F{$_c}$_p%f%b "
            exec {_starship_fd}< <(exec ${starship} prompt \
              --terminal-width="$COLUMNS" --keymap="''${KEYMAP:-}" \
              --status="''${STARSHIP_CMD_STATUS:-}" --pipestatus="''${STARSHIP_PIPE_STATUS[*]:-}" \
              --cmd-duration="''${STARSHIP_DURATION:-}" --jobs="$STARSHIP_JOBS_COUNT" 2>/dev/null) || return 0
            zle -F "$_starship_fd" _starship_async_cb || {
              exec {_starship_fd}<&-
              _starship_fd=0
            }
          }
          starship_zle-keymap-select() {
            # Completion and search keymaps use the same prompt as insert mode.
            [[ $KEYMAP == vicmd || ''${1-} == vicmd ]] || return 0
            _starship_async_render
            zle .reset-prompt
          }
          add-zsh-hook precmd _starship_async_render
          add-zsh-hook preexec _starship_async_cancel

          # Interrupted reads skip zle-line-finish.
          TRAPINT() { _transient-prompt-apply; return $(( 128 + $1 )) }
          _transient-prompt-apply() {
            zle || return 0
            local _c _p
            _starship_glyphs
            local PROMPT="%F{${colors.muted}}%D{%H:%M}%f %B%F{$_c}$_p%f%b "
            zle .reset-prompt
          }
          autoload -Uz add-zle-hook-widget
          add-zle-hook-widget zle-line-finish _starship_async_cancel
          add-zle-hook-widget zle-line-finish _transient-prompt-apply
        fi
      '';
    };
}
