{
  config,
  launchdAgent,
  lib,
  pkgs,
  theme,
  zshCompiled,
  ...
}:
let
  inherit (theme) roles;
  atuin = lib.getExe config.programs.atuin.package;
  ptyProxyInit = zshCompiled (
    pkgs.runCommand "atuin-pty-proxy-init" { }
      "mkdir $out && ${atuin} pty-proxy init zsh > $out/init.zsh"
  );
  shellInit = zshCompiled (
    pkgs.runCommand "atuin-init" { } ''
      mkdir config $out
      ln -s ${config.xdg.configFile."atuin/config.toml".source} config/config.toml
      HOME=$PWD ATUIN_CONFIG_DIR=$PWD/config ${atuin} init zsh ${lib.escapeShellArgs config.programs.atuin.flags} > $out/init.zsh
    ''
  );
in
{
  # --- [DAEMON]
  launchd.agents.atuin-daemon = launchdAgent {
    name = "atuin-daemon";
    argv = [
      atuin
      "daemon"
      "start"
      "--force"
    ];
    RunAtLoad = true;
    KeepAlive = true;
    ProcessType = "Interactive";
  };

  xdg.configFile."atuin/config.toml".onChange = ''
    run /bin/launchctl kickstart -k "gui/$UID/${config.launchd.agents.atuin-daemon.config.Label}"
  '';

  home.sessionVariables.ATUIN_LOG = "error";

  # --- [SHELL_INIT]
  programs.zsh = {
    envExtra = lib.mkOrder 600 ''
      [[ ! -o interactive ]] || source ${ptyProxyInit}/init.zsh
    '';
    initContent = lib.mkOrder 1005 ''
      if [[ $options[zle] = on ]]; then
        source ${shellInit}/init.zsh
      fi
    '';
  };

  programs.atuin = {
    enable = true;
    enableZshIntegration = false;
    package = pkgs.atuin-current;
    flags = [ "--bind-ai-resume" ];

    settings = {
      sync_address = "https://atuin.parametric-arsenal.cloud";
      daemon.enabled = true;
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
      theme.name = "dracula";
    };

    themes.dracula = {
      theme.name = "dracula";
      colors = {
        Base = roles.text.primary.hex;
        Muted = roles.text.muted.hex;
        Title = roles.accent.tertiary.hex;
        Annotation = roles.text.muted.hex;
        Guidance = roles.accent.primary.hex;
        Important = roles.accent.secondary.hex;
        AlertInfo = roles.state.info.hex;
        AlertWarn = roles.state.warning.hex;
        AlertError = roles.state.danger.hex;
      };
    };
  };
}
