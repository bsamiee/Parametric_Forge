{ portOptions, siteOptions, ... }:
let

  # --- [SETTINGS] -----------------------------------------------------------------------

  resumeCommands = {
    claude = "claude --resume {id}";
    codex = "codex resume --no-daemon {id}";
    antigravity = "agy --remote-control --conversation={id}";
  };

  settings = {
    show_whats_new = false;
    pty_proxy.enabled = true;
    output = {
      enabled = true;
      max_disk_usage = "10GiB";
      command_filter = [
        "^\\s*(cd\\s+\\S+\\s*(&&|;)\\s*)?(cat|bat|head|tail|nl|less|sed\\s+-[a-zA-Z]*n[a-zA-Z]*)\\s[^;&|\\n]*$"
      ];
    };
    threads = {
      enabled = true;
      capture_tools = false;
      filter_mode = "workspace";
      resume_chooser = false;
    };
    search_mode = "daemon-fuzzy";
    search_mode_shell_up_key_binding = "prefix";
    filter_mode_shell_up_key_binding = "global";
    search = {
      filters = [
        "workspace"
        "directory"
        "session"
        "global"
        "host"
        "session-preload"
      ];
      shells = "all";
    };
    # Compiled default stays false for old installs, and Atuin's generated config sets true
    enter_accept = true;
    command_chaining = true;
    smart_sort = true;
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
    cwd_filter = [ "/(?:\\.git|node_modules|target/(?:debug|release))(?:/|$)" ];
    history_format = "{time} {directory} ❯ {command}";
    stats = {
      common_prefix = [
        "sudo"
        "run0"
        "time"
        "nohup"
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
  };
in
{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.atuin =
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
      inherit (theme) roles;
      themeFile = "themes/${theme.name}.toml";
    in
    {
      options = {
        syncAddress = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        logsDir = lib.mkOption {
          type = lib.types.str;
          default = "~/.local/state/atuin/logs";
        };
        resumeCommands = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = resumeCommands;
        };
        # Files whose reads Atuin keeps out of captured output
        sensitiveFiles = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
      };
      config = {
        package = lib.mkDefault (pkgFor "atuin");
        envDefault.ATUIN_CONFIG_DIR = pkgs.linkFarm "atuin-config" {
          "config.toml" = formatFile "toml" pkgs "config.toml" (
            lib.recursiveUpdate settings {
              daemon = {
                enabled = true;
                systemd_socket = pkgs.stdenv.hostPlatform.isLinux;
              };
              logs = {
                dir = config.logsDir;
                level = "error";
                retention = "14d";
              };
              threads.resume = config.resumeCommands;
              security.sensitive_files = config.sensitiveFiles;
              theme.name = theme.name;
            }
            // lib.optionalAttrs (config.syncAddress != null) { sync_address = config.syncAddress; }
          );
          ${themeFile} = formatFile "toml" pkgs (baseNameOf themeFile) {
            theme.name = theme.name;
            colors = theme.hexOf {
              Base = roles.text.primary;
              Muted = roles.text.muted;
              Title = roles.accent.tertiary;
              Annotation = roles.text.muted;
              Guidance = roles.accent.primary;
              Important = roles.accent.secondary;
              AlertInfo = roles.state.info;
              AlertWarn = roles.state.warning;
              AlertError = roles.state.danger;
              SyntaxCommand = roles.syntax.function;
              SyntaxFlag = roles.syntax.operator;
              SyntaxString = roles.syntax.string;
              SyntaxVariable = roles.syntax.variable;
              SyntaxOperator = roles.syntax.operator;
              SyntaxComment = roles.syntax.comment;
            };
          };
        };
      };
    };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [NIXOS]

    nixos.atuin =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.services) atuin;
        inherit (config.local.site.network.github) owner;
        state = "atuin";

        # Owner account registers once, and later boots reset only its password
        ownerAccount =
          let
            userCommand = "${lib.getExe' atuin.package "atuin-server"} admin user";
            username = lib.escapeShellArg owner;
          in
          pkgs.writeShellScript "atuin-owner-account" ''
            password="$CREDENTIALS_DIRECTORY/password"
            ${userCommand} set-password ${username} <"$password" \
              || exec ${userCommand} create --email ${lib.escapeShellArg "${owner}@users.noreply.github.com"} ${username} <"$password"
          '';
      in
      {
        imports = [
          portOptions
          siteOptions
        ];

        # --- [DEFINITIONS]

        local.ports.${toString atuin.port} = "atuin";
        local.routes.atuin = { };
        local.machineSecrets.secrets.atuin-password = {
          ref = config.local.user.onePassword.ref "ATUIN_PASSWORD/credential";
          services = [ "atuin" ];
        };

        # --- [ATUIN]

        services.atuin = {
          enable = true;
          package = pkgs.local.atuin;
          maxHistoryLength = 65536;
          database = {
            createLocally = false;
            # Server opens the database in WAL mode and creates it when missing
            uri = "sqlite:///var/lib/${state}/atuin.db";
          };
        };

        systemd.services.atuin = {
          environment = {
            RUST_LOG = "warn,atuin_server=info";
            ATUIN_TRUSTED_PROXIES = "127.0.0.1/32,::1/128";
          };
          serviceConfig = {
            LoadCredential = [ "password:${config.local.machineSecrets.secrets.atuin-password.path}" ];
            ExecStartPre = [ ownerAccount ];
            StateDirectory = state;
            Restart = "on-failure";
            RestartSec = "5s";
          };
        };
      };

    # --- [HOME_MANAGER]

    homeManager.base =
      {
        config,
        lib,
        pkgs,
        zshHasEditor,
        zshInit,
        zshOrder,
        ...
      }:
      let
        atuin = lib.getExe config.programs.atuin.package;

        # --- [ZSH_INIT_SCRIPT]

        ptyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
          ${atuin} pty-proxy init zsh > $out/init.zsh
        '';
        shellInit = zshInit "atuin-init" { } ''
          HOME="$TMPDIR" ATUIN_PTY_PROXY__ENABLED=false ${atuin} init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail \
              '(ATUIN_SHELL=zsh atuin __internal prepare-search-index >/dev/null 2>&1 &)' \
              ""
        '';
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.atuin.resumeCommands = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = resumeCommands;
        };

        # --- [PACKAGES]

        config.programs.atuin = {
          enable = true;
          package = pkgs.wrapped.atuin.wrap {
            syncAddress = config.local.site.network.services.atuin.url;
            logsDir = "${config.xdg.stateHome}/atuin/logs";
            inherit (config.local.atuin) resumeCommands;
            sensitiveFiles =
              let
                inherit (config.home) sessionVariables;
                inherit (config.xdg) configHome;
              in
              [
                "${dirOf config.local.secrets.sessionCache}/**"
                "${sessionVariables.MCP_REMOTE_CONFIG_DIR}/**"
                config.local.secrets.gamServiceAccount
                "${configHome}/doppler/**"
                "${configHome}/rclone/**"
                "${sessionVariables.DOCKER_CONFIG}/config.json"
                "${sessionVariables.GNUPGHOME}/private-keys-v1.d/**"
                "${sessionVariables.AWS_CLI_CACHE_DIR}/**"
              ];
          };
          daemon.enable = true;
        };

        # --- [CONFIG_FILES]

        # Wrapper ATUIN_CONFIG_DIR holds the whole configuration
        config.xdg.configFile."atuin/config.toml".enable = false;

        # --- [LAUNCHD]

        # --force takes over a daemon that a shell client started before the agent
        config.launchd.agents.atuin-daemon.config.ProgramArguments = lib.mkForce [
          atuin
          "daemon"
          "start"
          "--force"
        ];

        # --- [ZSH_INIT]

        config.programs.zsh = {
          envExtra = lib.mkOrder zshOrder.env.atuinPtyProxy ''
            [[ ! -o interactive || ''${TERM-} == dumb ]] || source ${ptyProxyInit}/init.zsh
          '';
          initContent = lib.mkOrder zshOrder.atuin ''
            if ${zshHasEditor}; then
              source ${shellInit}/init.zsh
              ZSH_AUTOSUGGEST_STRATEGY=(history)
            fi
          '';
        };
      };
  };
}
