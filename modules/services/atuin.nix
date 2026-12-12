{
  aspects,
  launchdJob,
  siteOptions,
  ...
}:
let

  # --- [SETTINGS] -----------------------------------------------------------------------

  defaultPort = 8888;
  defaultMetricsPort = 9001;
  defaultResumeCommands = {
    claude = "claude --resume {id}";
    codex = "codex resume --no-daemon {id}";
    antigravity = "agy --remote-control --conversation={id}";
  };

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
        inherit (network.github) owner;
        cfgAtuin = config.local.atuin;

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
            ${server} admin user create --email ${lib.escapeShellArg "${owner}@users.noreply.github.com"} ${lib.escapeShellArg owner} <"$password" \
              || ${server} admin user set-password ${lib.escapeShellArg owner} <"$password"
          '';
      in
      {
        imports = [
          aspects.nixos.systemd-hardening
          siteOptions
        ];

        # --- [OPTIONS]

        options.local.atuin = {
          port = lib.mkOption {
            type = lib.types.port;
            default = defaultPort;
          };
          metricsPort = lib.mkOption {
            type = lib.types.port;
            default = defaultMetricsPort;
          };
        };

        # --- [DEFINITIONS]

        config.local.routes.${name} = {
          inherit (cfgAtuin) port;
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
          inherit (cfgAtuin) port;
          maxHistoryLength = 65536;
        };

        config.systemd.services.${name} = {
          environment = {
            RUST_LOG = "warn,atuin_server=info";
            ATUIN_TRUSTED_PROXIES = "127.0.0.1/32,::1/128";
            ATUIN_METRICS__ENABLE = "true";
          }
          // lib.optionalAttrs (cfgAtuin.metricsPort != defaultMetricsPort) {
            ATUIN_METRICS__PORT = toString cfgAtuin.metricsPort;
          };
          hardening = {
            profile = "network";
            dynamicUser = true;
            memoryDenyWriteExecute = true;
            privateTmp = "disconnected";
            maxExposure = 40;
          };
          serviceConfig = {
            LoadCredential = [ "password:${config.local.machineSecrets.secrets.atuin-password.path}" ];
            ExecStartPre = [ ownerAccount ];
          };
        };
      };

    # --- [HOME_MANAGER]

    homeManager.base =
      {
        config,
        lib,
        pkgs,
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
                substituteInPlace $out/init.zsh --replace-fail \
                  '  elif __atuin_pty_proxy_answer=$(atuin __internal pty-proxy-active 2>/dev/null) &&' \
                  '  elif [[ -n ''${ATUIN_PTY_PROXY_SOCKET-} ]] && () {
              zmodload -F zsh/stat b:zstat 2>/dev/null || return 1
              local -A _st
              zstat -H _st -f 0 2>/dev/null && [[ $ATUIN_PTY_PROXY_SOCKET == */pty-proxy-''${_st[device]}-''${_st[rdev]}.sock && -S $ATUIN_PTY_PROXY_SOCKET ]]
            }; then
            __atuin_pty_proxy_owns_tty=1
          elif [[ -n ''${ZSH_EXECUTION_STRING+x} ]]; then
            __atuin_pty_proxy_owns_tty=0
          elif __atuin_pty_proxy_answer=$(atuin __internal pty-proxy-active 2>/dev/null) &&'
        '';

        atuinShellInit = zshInit "atuin-init" { } ''
              HOME=$PWD ${atuin} init zsh > $out/init.zsh
              substituteInPlace $out/init.zsh \
                --replace-fail \
                  'export ATUIN_SESSION=$(atuin uuid)' \
                  'printf -v ATUIN_SESSION "%012x7%03x%04x%03x%03x%03x%03x" $(( EPOCHREALTIME * 1000 )) $(( RANDOM & 0xfff )) $(( 0x8000 | (RANDOM & 0x3fff) )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff )) $(( RANDOM & 0xfff ))
          export ATUIN_SESSION' \
                --replace-fail \
                  'if [[ -z ''${__atuin_pty_proxy_owns_tty-} ]] && [[ -n ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then' \
                  'if [[ -t 0 && -t 1 ]] && [[ -z ''${__atuin_pty_proxy_owns_tty-} ]] && [[ -n ''${ATUIN_PTY_PROXY_ACTIVE-} ]]; then' \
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
            [[ ! -o zle ]] || source ${atuinShellInit}/init.zsh
          '';
        };

        config.local.zsh.deferred = {
          atuin-autosuggest = lib.hm.dag.entryAfter [
            "zsh-autosuggestions"
          ] "ZSH_AUTOSUGGEST_STRATEGY=(history)";
          atuin-index = lib.hm.dag.entryAnywhere "(ATUIN_SHELL=zsh ${atuin} __internal prepare-search-index >/dev/null 2>&1 &)";
        };
      };
  };
}
