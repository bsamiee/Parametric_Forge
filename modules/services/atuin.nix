{
  lib,
  siteOptions,
  ...
}:
let

  # --- [SETTINGS] -----------------------------------------------------------------------

  defaultResumeCommands = {
    claude = "claude --resume {id}";
    codex = "codex resume --no-daemon {id}";
    antigravity = "agy --remote-control --conversation={id}";
  };

  # Site-free Atuin defaults shared by local.wrappers.atuin and Wave A Home Manager settings
  baseAtuinSettings = {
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
    # Compiled default stays false for old installs; Atuin's generated config sets true
    enter_accept = true;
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

  themeOf =
    theme:
    let
      inherit (theme) roles;
    in
    {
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
        SyntaxCommand = roles.syntax.function;
        SyntaxFlag = roles.syntax.operator;
        SyntaxString = roles.syntax.string;
        SyntaxVariable = roles.syntax.variable;
        SyntaxOperator = roles.syntax.operator;
        SyntaxComment = roles.syntax.comment;
      };
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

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
      inherit (pkgs.stdenv.hostPlatform) isLinux;
      atuinSettings =
        baseAtuinSettings
        // {
          show_whats_new = false;
          daemon = {
            enabled = true;
            systemd_socket = isLinux;
          };
          logs = {
            dir = config.logsDir;
            level = "error";
            retention = "14d";
          };
          security.sensitive_files = [
            "~/.local/state/op/**"
            "~/.local/state/mcp-auth/**"
            "~/.config/pg/pgpass"
            "~/.config/gam/oauth2service.json"
            "~/.config/doppler/**"
            "~/.config/rclone/**"
            "~/.config/docker/config.json"
            "~/.local/share/gnupg/private-keys-v1.d/**"
            "~/.cache/aws/**"
          ];
          threads = baseAtuinSettings.threads // {
            resume = config.resumeCommands;
          };
          theme.name = theme.name;
        }
        // lib.optionalAttrs (config.syncAddress != null) {
          sync_address = config.syncAddress;
        };
      atuinConfigFile = formatFile "toml" pkgs "config.toml" atuinSettings;
      atuinThemeFile = formatFile "toml" pkgs "${theme.name}.toml" (themeOf theme);
      atuinConfigDir = pkgs.linkFarm "atuin-config" [
        {
          name = "config.toml";
          path = atuinConfigFile;
        }
        {
          name = "themes/${theme.name}.toml";
          path = atuinThemeFile;
        }
      ];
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
          default = defaultResumeCommands;
        };
      };
      config = {
        package = lib.mkDefault (pkgFor "atuin");
        envDefault.ATUIN_CONFIG_DIR = atuinConfigDir;
        buildCommand.validateConfig = lib.mkIf (pkgs.stdenv.buildPlatform.canExecute pkgs.stdenv.hostPlatform) ''
          HOME="$TMPDIR" ATUIN_CONFIG_DIR=${atuinConfigDir} ${lib.getExe config.package} config check
        '';
        passthru.config = atuinConfigFile;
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
        inherit (config.local) user;
        inherit (config.local.site) network;
        inherit (config.services.onepassword-secrets) secretPaths;
        inherit (network.github) owner;

        # --- [ENDPOINT]

        name = "atuin";

        # --- [OWNER_ACCOUNT]

        # Creates the owner on the first start and resets its password on each later one
        ownerAccount =
          let
            server = lib.getExe' config.services.atuin.package "atuin-server";
          in
          pkgs.writeShellScript "atuin-owner-account" ''
            password="$CREDENTIALS_DIRECTORY/password"
            ${server} admin user create --email ${owner}@users.noreply.github.com ${owner} <"$password" \
              || ${server} admin user set-password ${owner} <"$password"
          '';
      in
      {
        imports = [ siteOptions ];

        # --- [DEFINITIONS]

        local.routes.${name}.port = 8888;

        # --- [OPNIX]

        services.onepassword-secrets.secrets.atuinPassword = {
          reference = user.onePassword.ref "ATUIN_PASSWORD/credential";
          services = [ name ];
        };

        # --- [ATUIN]

        services.atuin = {
          enable = true;
          # The client's release, which the replaced container ran and whose migrations shaped the restored database
          package = pkgs.local.atuin;
          inherit (config.local.routes.${name}) port;
          database = {
            createLocally = false;
            uri = "sqlite:///var/lib/${name}/atuin.db";
          };
        };
        systemd.services.${name} = {
          environment.RUST_LOG = "warn,atuin_server=info";
          serviceConfig = {
            StateDirectory = name;
            LoadCredential = [ "password:${secretPaths.atuinPassword}" ];
            ExecStartPre = [ ownerAccount ];
          };
        };
      };

    # --- [HOME_MANAGER]

    # Wave A retains zsh-init.patch-backed Home Manager setup; Phase 04 switches atomically to pkgs.wrapped.atuin.wrap
    homeManager.base =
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
        inherit (config.local) theme;
        inherit (config.local.site) network;

        # --- [ZSH_INIT_SCRIPT]

        atuin = lib.getExe config.programs.atuin.package;
        atuinPtyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
          ${atuin} pty-proxy init zsh > $out/init.zsh
        '';
        atuinShellInit = zshInit "atuin-init" { } ''
          mkdir config
          ln -s ${config.xdg.configFile."atuin/config.toml".source} config/config.toml
          HOME=$PWD ATUIN_CONFIG_DIR=$PWD/config ${atuin} init zsh ${lib.escapeShellArgs config.programs.atuin.flags} > $out/init.zsh
        '';
      in
      {
        imports = [ siteOptions ];

        # --- [DEFINITIONS]

        local.maintenance.tasks.atuin-logs = ''
          prune 14 ${lib.escapeShellArg "${config.xdg.stateHome}/atuin/logs"}
        '';

        # --- [ATUIN]

        home.sessionVariables.ATUIN_LOG = "error";

        programs.atuin = {
          enable = true;
          package = pkgFor "atuin";
          daemon = {
            enable = true;
            logLevel = "error";
          };

          settings = baseAtuinSettings // {
            sync_address = network.atuin.url;
            threads = baseAtuinSettings.threads // {
              resume = defaultResumeCommands;
            };
            theme.name = theme.name;
          };

          themes.${theme.name} = themeOf theme;
        };

        # --- [LAUNCHD]

        launchd.agents.atuin-daemon = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
          config = {
            ProgramArguments = lib.mkAfter [ "--force" ];
            ProcessType = lib.mkForce "Interactive";
          };
        };

        # --- [ZSH_INIT]

        programs.zsh.envExtra = lib.mkOrder zshOrder.env.atuinPtyProxy ''
          [[ ! -o interactive ]] || source ${atuinPtyProxyInit}/init.zsh
        '';

        programs.zsh.initContent = lib.mkOrder zshOrder.atuin ''
          if [[ -o zle ]]; then
            source ${atuinShellInit}/init.zsh
            ZSH_AUTOSUGGEST_STRATEGY=(history)
          fi
        '';
      };
  };
}
