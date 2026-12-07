{ config, ... }:
let
  inherit (config.local) org services;
in
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      zshInit,
      zshOrder,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) theme;
      inherit (theme) roles;

      # --- [ZSH_INIT_SCRIPTS] -----------------------------------------------------------
      atuin = lib.getExe config.programs.atuin.package;
      atuinPtyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
        ${atuin} pty-proxy init zsh > $out/init.zsh
        substituteInPlace $out/init.zsh --replace-fail \
          '  elif __atuin_pty_proxy_answer=$(atuin __internal pty-proxy-active 2>/dev/null) &&' \
          '  elif [[ -z ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then
            __atuin_pty_proxy_owns_tty=0
          elif __atuin_pty_proxy_answer=$(atuin __internal pty-proxy-active 2>/dev/null) &&'
      '';
      atuinShellInit = zshInit "atuin-init" { } ''
        mkdir config
        ln -s ${config.xdg.configFile."atuin/config.toml".source} config/config.toml
        HOME=$PWD ATUIN_CONFIG_DIR=$PWD/config ${atuin} init zsh ${lib.escapeShellArgs config.programs.atuin.flags} > $out/init.zsh
        substituteInPlace $out/init.zsh \
          --replace-fail \
            'if [ -n "''${ZSH_AUTOSUGGEST_STRATEGY:-}" ]; then
            ZSH_AUTOSUGGEST_STRATEGY=("atuin" "''${ZSH_AUTOSUGGEST_STRATEGY[@]}")
        else
            ZSH_AUTOSUGGEST_STRATEGY=("atuin")
        fi' \
            "" \
          --replace-fail \
            '    export ATUIN_SESSION=$(atuin uuid)' \
            '    zmodload -F zsh/datetime p:EPOCHREALTIME
            _atuin_t=''${EPOCHREALTIME}
            _atuin_ms=$(( ''${_atuin_t%.*} * 1000 + 10#''${''${(r:3::0:)''${_atuin_t#*.}}:0:3} ))
            printf -v ATUIN_SESSION "%012x7%03x%04x%03x%03x%03x%03x" $_atuin_ms $(( RANDOM & 0xfff )) $(( 0x8000 | (RANDOM & 0x3fff) )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff ))
            export ATUIN_SESSION
            unset _atuin_t _atuin_ms' \
          --replace-fail \
            'if [[ -z ''${__atuin_pty_proxy_owns_tty-} ]] && [[ -n ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then' \
            'if [[ -t 0 && -t 1 ]] && [[ -z ''${__atuin_pty_proxy_owns_tty-} ]] && [[ -n ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then'
      '';
    in
    {
      home.sessionVariables.ATUIN_LOG = "error";

      # --- [DAEMON_DARWIN] --------------------------------------------------------------
      launchd.agents.atuin-daemon = lib.mkIf isDarwin {
        waitForNixStore = false;
        launcher.name = "atuin";
        config = {
          Label = "${org.reverseDns}.atuin-daemon";
          ProgramArguments = lib.mkForce [
            atuin
            "daemon"
            "start"
            "--force"
          ];
          RunAtLoad = true;
          ProcessType = lib.mkForce "Interactive";
        };
      };

      programs = {
        # --- [ZSH_INIT] -----------------------------------------------------------------
        zsh = {
          envExtra = lib.mkOrder 600 ''
            [[ ! -o interactive ]] || source ${atuinPtyProxyInit}/init.zsh
          '';

          initContent = lib.mkOrder zshOrder.atuin ''
            if [[ $options[zle] = on ]]; then
              source ${atuinShellInit}/init.zsh
            fi
          '';
        };

        # --- [ATUIN] --------------------------------------------------------------------
        atuin = {
          enable = true;
          package = pkgFor "atuin";
          daemon = {
            enable = true;
            logLevel = "error";
          };

          settings = {
            sync_address = services.atuin.url;
            output = {
              enabled = true;
              max_disk_usage = "10GiB";
              command_filter = [
                "^\\s*(cd\\s+\\S+\\s*(&&|;)\\s*)?(cat|bat|head|tail|nl|less|sed\\s+-[a-zA-Z]*n[a-zA-Z]*)\\s[^;&|\\n]*$"
              ];
            };
            threads = {
              enabled = true;
              capture_tool_output = false;
              filter_mode = "workspace";
              resume.codex = "codex resume --no-daemon {id}";
            };
            update_check = false;
            search_mode = "daemon-fuzzy";
            search_mode_shell_up_key_binding = "prefix";
            filter_mode = "workspace";
            filter_mode_shell_up_key_binding = "global";
            search.filters = [
              "workspace"
              "directory"
              "session"
              "global"
            ];
            command_chaining = true;
            ctrl_n_shortcuts = true;
            style = "full";
            inline_height = 50;
            inline_height_shell_up_key_binding = 15;
            invert = true;
            preview.strategy = "fixed";
            max_preview_height = 6;
            keymap_mode = "auto";
            word_jump_mode = "subl";
            word_chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-";
            scroll_context_lines = 2;
            ui.columns = [
              "exit"
              "duration"
              "time"
              {
                type = "directory";
                width = 24;
              }
              "command"
            ];
            history_filter = [ "^echo wait(ing)?$" ];
            cwd_filter = [
              ".*/\\.git/.*"
              ".*/node_modules/.*"
              ".*/target/debug/.*"
              ".*/target/release/.*"
            ];
            history_format = "{time} {directory} ❯ {command}";
            keymap.emacs.down = "select-next";
            stats = {
              common_prefix = [
                "sudo"
                "time"
                "nohup"
              ];
              common_subcommands = [
                "git"
                "cargo"
                "pnpm"
                "docker"
              ];
              ignored_commands = [
                "ls"
                "cd"
                "pwd"
                "exit"
                "clear"
                "history"
              ];
            };
            theme.name = theme.name;
          };

          themes.${theme.name} = {
            theme.name = theme.name;
            colors = lib.mapAttrs (_: c: c.hex) {
              Base = roles.text.primary;
              Muted = roles.text.muted;
              Title = roles.accent.tertiary;
              Annotation = roles.text.muted;
              Guidance = roles.accent.primary;
              Important = roles.accent.secondary;
              AlertInfo = roles.state.info;
              AlertWarn = roles.state.warning;
              AlertError = roles.state.danger;
            };
          };
        };
      };
    };
}
