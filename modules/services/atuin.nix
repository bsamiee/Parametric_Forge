{
  config,
  portOptions,
  siteOptions,
  ...
}:
let
  inherit (config.local.secrets) refs;
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Server owner password, and the Windows guest's sync login
  local.secrets.refs = {
    ATUIN_USERNAME = {
      item = "ATUIN_PASSWORD";
      field = "username";
    };
    ATUIN_PASSWORD.field = "credential";
    ATUIN_KEY.field = "credential";
  };

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.atuin =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      theme,
      wlib,
      ...
    }:
    let
      inherit (theme) roles;
    in
    {
      imports = [ wlib.wrapperModules.atuin ];
      package = lib.mkOverride 900 (pkgFor "atuin");
      settings = {
        show_whats_new = false;
        # Linux daemons take the systemd user socket, which autostart cannot share
        daemon = {
          enabled = true;
          systemd_socket = lib.mkIf pkgs.stdenv.hostPlatform.isLinux true;
          autostart = lib.mkIf (!pkgs.stdenv.hostPlatform.isLinux) true;
        };
        output = {
          enabled = true;
          max_disk_usage = "10GiB";
          command_filter = [
            "^\\s*(cd\\s+\\S+\\s*(&&|;)\\s*)?(cat|bat|head|tail|nl|less|sed\\s+-[a-zA-Z]*n[a-zA-Z]*)\\s[^;&|\\n]*$"
          ];
        };
        threads = {
          enabled = true;
          # Tool call inputs and diffs stay while bulky outputs go; key comes from the package patch
          capture_tool_output = false;
          filter_mode = "workspace";
          resume_chooser = false;
          resume = {
            claude = "claude --resume {id}";
            codex = "codex resume --no-daemon {id}";
            antigravity = "agy --remote-control --conversation={id}";
          };
        };
        # Daemon judges recalled threads and history with the owner's Claude login (`claude -p --model haiku`)
        interrupt = {
          enabled = true;
          judge_backend = "claude";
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
        # Either separator, so the Windows guest's copy of these settings filters its paths too
        cwd_filter = [ "[/\\\\](?:\\.git|node_modules|target[/\\\\](?:debug|release))(?:[/\\\\]|$)" ];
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
        logs = {
          level = "error";
          retention = "14d";
        };
        theme.name = theme.name;
      };
      constructFiles.theme = {
        relPath = "${dirOf config.constructFiles.generatedConfig.relPath}/themes/${theme.name}.toml";
        format = "toml";
        value = {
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
        local.routes.atuin.address = atuin.host;
        services.onepassword-secrets.secrets.atuinPassword = {
          reference = refs.ATUIN_PASSWORD.ref;
          services = [ "atuin" ];
        };

        # --- [ATUIN]

        services.atuin = {
          enable = true;
          package = pkgs.local.atuin;
          database = {
            createLocally = false;
            # Server opens the database in WAL mode and creates it when missing
            uri = "sqlite:///var/lib/${state}/atuin.db";
          };
        };

        systemd.services.atuin = {
          environment = {
            RUST_LOG = "warn,atuin_server=info";
            # Traefik dials the route address, which is therefore the source of every proxied request
            ATUIN_TRUSTED_PROXIES = config.local.routes.atuin.address;
          };
          serviceConfig = {
            LoadCredential = [ "password:${config.services.onepassword-secrets.secretPaths.atuinPassword}" ];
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
        # Session id and proxy probe read no configuration, so each shell start skips the wrapper
        bare = lib.getExe config.programs.atuin.package.configuration.package;
        probe = lib.escapeShellArg "${bare} __internal pty-proxy-active";

        # --- [ZSH_INIT_SCRIPT]

        # Probe and exec name the same closure, as the probe exists to prove the exec target runs
        ptyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
          ${atuin} pty-proxy init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail 'atuin __internal pty-proxy-active' ${probe} \
            --replace-fail 'exec atuin pty-proxy' ${lib.escapeShellArg "exec ${atuin} pty-proxy"}
        '';
        shellInit = zshInit "atuin-init" { } ''
          HOME="$TMPDIR" ${atuin} init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail \
              '(ATUIN_SHELL=zsh atuin __internal prepare-search-index >/dev/null 2>&1 &)' \
              "" \
            --replace-fail 'atuin __internal pty-proxy-active' ${probe} \
            --replace-fail '$(atuin uuid)' ${lib.escapeShellArg "$(${bare} uuid)"}
        '';
      in
      {
        imports = [ siteOptions ];

        # --- [PACKAGES]

        # Wrapper ATUIN_CONFIG_DIR holds the whole configuration, so hooks, MCP and launchd read one file
        programs.atuin = {
          enable = true;
          package = pkgs.wrapped.atuin.wrap {
            settings.sync_address = config.local.site.network.services.atuin.url;
            settings.logs.dir = "${config.xdg.stateHome}/atuin/logs";
            settings.security.sensitive_files =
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

        xdg.configFile."atuin/config.toml".enable = false;

        # --- [LAUNCHD]

        # --force takes over a daemon that a shell client autostarted before the agent
        # Every command's history start waits up to 2 s on the daemon, so builds that saturate the machine must not throttle it
        launchd.agents.atuin-daemon.config.ProcessType = lib.mkForce "Interactive";
        launchd.agents.atuin-daemon.config.ProgramArguments = lib.mkForce [
          atuin
          "daemon"
          "start"
          "--force"
        ];

        # --- [ZSH_INIT]

        programs.zsh = {
          # Atuin refuses the proxy under -c, but only after starting a process to ask
          envExtra = lib.mkOrder zshOrder.env.atuinPtyProxy ''
            [[ ! -o interactive || ! -t 0 || ! -t 1 || -n ''${ZSH_EXECUTION_STRING+x} || ''${TERM-} == (dumb|linux) || -n ''${CLAUDECODE-}''${CODEX_SANDBOX-}''${ANTIGRAVITY_AGENT-} ]] || source ${ptyProxyInit}/init.zsh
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
