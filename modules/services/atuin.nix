{
  aspects,
  launchdJob,
  siteOptions,
  ...
}:
let

  # --- [SETTINGS] -----------------------------------------------------------------------

  defaultMetricsPort = 9001;
  defaultResumeCommands = {
    claude = "claude --resume {id}";
    codex = "codex resume --no-daemon {id}";
    antigravity = "agy --remote-control --conversation={id}";
  };

  baseAtuinSettings = {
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
      inherit (pkgs.stdenv.hostPlatform) isLinux;
      atuinSettings =
        baseAtuinSettings
        // {
          show_whats_new = false;
          daemon = {
            enabled = true;
          }
          // lib.optionalAttrs isLinux {
            systemd_socket = true;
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
        passthru = {
          config = atuinConfigFile;
          theme = atuinThemeFile;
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
        inherit (config.local) user;
        inherit (config.local.site) network;
        inherit (network.github) owner;
        cfgAtuin = config.local.atuin;
        inherit (config.services) atuin postgresql;
        inherit (config.local.postgresql) socketDirectory;

        # --- [ENDPOINT]

        name = "atuin";

        # --- [OWNER_ACCOUNT]

        # An existing account keeps its sessions, and only the first boot needs registration.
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
          aspects.nixos.postgresql
          aspects.nixos.routes
          aspects.nixos.systemd-hardening
          siteOptions
        ];

        # --- [OPTIONS]

        options.local.atuin.metricsPort = lib.mkOption {
          type = lib.types.port;
          default = defaultMetricsPort;
        };

        # --- [DEFINITIONS]

        config.local.ports = {
          ${toString atuin.port} = name;
          ${toString cfgAtuin.metricsPort} = "${name}.metrics";
        };

        config.local.routes.${name} = {
          address = atuin.host;
          subroutes.metrics = {
            port = cfgAtuin.metricsPort;
            paths = [ "/metrics" ];
            allowlist = network.tailnet.cidrs;
          };
        };

        config.local.machineSecrets.secrets.atuin-password = {
          ref = user.onePassword.ref "ATUIN_PASSWORD/credential";
          services = [ name ];
        };

        # --- [ATUIN]

        config.services.atuin = {
          enable = true;
          package = pkgs.local.atuin;
          maxHistoryLength = 65536;
          database.uri = lib.mkDefault (
            if !atuin.database.createLocally then
              null
            else if socketDirectory == null then
              throw "Atuin's local database requires a PostgreSQL socket directory"
            else
              "postgresql:///atuin?host=${lib.escapeURL socketDirectory}&port=${toString postgresql.settings.port}"
          );
        };

        config.systemd.services.${name} = {
          environment = {
            # systemd expands specifiers in Environment=, including URL-encoded socket paths.
            ATUIN_DB_URI = lib.mkIf (atuin.database.uri != null) (
              lib.mkForce (lib.replaceString "%" "%%" atuin.database.uri)
            );
            RUST_LOG = "warn,atuin_server=info";
            ATUIN_TRUSTED_PROXIES = "127.0.0.1/32,::1/128";
            ATUIN_METRICS__ENABLE = "true";
          }
          // lib.optionalAttrs (cfgAtuin.metricsPort != defaultMetricsPort) {
            ATUIN_METRICS__PORT = toString cfgAtuin.metricsPort;
          };
          hardening = {
            profile = "network";
            privateTmp = "disconnected";
            maxExposure = 40;
          };
          serviceConfig = {
            LoadCredential = [ "password:${config.local.machineSecrets.secrets.atuin-password.path}" ];
            ExecStartPre = [ ownerAccount ];
            Restart = "on-failure";
            RestartSec = "5s";
            RestartSteps = 4;
            RestartMaxDelaySec = "1min";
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
        inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
        inherit (config.local) host;

        # --- [PACKAGE]

        atuinPkg = pkgs.wrapped.atuin.wrap {
          syncAddress = config.local.site.network.services.atuin.url;
          logsDir = "${config.xdg.stateHome}/atuin/logs";
          inherit (config.local.atuin) resumeCommands;
        };
        atuin = lib.getExe atuinPkg;

        # --- [ZSH_INIT_SCRIPT]

        atuinPtyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
          ${atuin} pty-proxy init zsh > $out/init.zsh
        '';

        atuinShellInit = zshInit "atuin-init" { } ''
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
          default = defaultResumeCommands;
        };
        # --- [USER_SERVICES]

        config.systemd.user = lib.mkIf isLinux {
          services.atuin-daemon = {
            Unit = {
              Description = "Atuin daemon";
              Requires = [ "atuin-daemon.socket" ];
            };
            Install = {
              Also = [ "atuin-daemon.socket" ];
              WantedBy = [ "default.target" ];
            };
            Service = {
              ExecStart = "${atuin} daemon start";
              Restart = "on-failure";
              RestartSteps = 3;
              RestartMaxDelaySec = 6;
            };
          };
          sockets.atuin-daemon = {
            Unit.Description = "Atuin daemon socket";
            Install.WantedBy = [ "sockets.target" ];
            Socket = {
              ListenStream = "%t/atuin.sock";
              SocketMode = "0600";
              RemoveOnStop = true;
            };
          };
        };

        # --- [PACKAGES]

        config.home.packages = [ atuinPkg ];

        # --- [CONFIG_FILES]

        config.home.file.".atuin/themes/${config.local.theme.name}.toml".source = atuinPkg.theme;

        # --- [LAUNCHD]

        config.launchd.agents.atuin-daemon = lib.mkIf isDarwin {
          enable = true;
          restartTriggers = [ atuinPkg.config ];
          config = launchdJob {
            name = "atuin-daemon";
            argv = [
              atuin
              "daemon"
              "start"
              "--force"
            ];
            logDir = "${host.logDir}/launchd";
            extra = {
              KeepAlive = {
                Crashed = true;
                SuccessfulExit = false;
              };
              ProcessType = "Standard";
              LowPriorityBackgroundIO = true;
            };
          };
        };

        # --- [ZSH_INIT]

        config.programs.zsh = {
          envExtra = lib.mkOrder zshOrder.env.atuinPtyProxy ''
            [[ ! -o interactive || ''${TERM-} == dumb ]] || source ${atuinPtyProxyInit}/init.zsh
          '';

          initContent = lib.mkOrder zshOrder.atuin ''
            if ${zshHasEditor}; then
              source ${atuinShellInit}/init.zsh
              ZSH_AUTOSUGGEST_STRATEGY=(history)
            fi
          '';
        };

        config.local.zsh.deferred.atuin-index = lib.hm.dag.entryAnywhere ''
          ATUIN_SHELL=zsh ${atuin} __internal prepare-search-index >/dev/null 2>&1 &!
        '';
      };
  };
}
