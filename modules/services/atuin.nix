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

  # Owner password and sync encryption key
  local.secrets.refs = {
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
      # The package builds atuin-server on Linux alone, where the NixOS module runs it
      wrapperVariants.atuin-server.enable = pkgs.stdenv.hostPlatform.isLinux;
      settings = {
        show_whats_new = false;
        # Linux daemons take the systemd user socket and Darwin daemons a launchd agent, so shell autostart stays off
        daemon = {
          enabled = true;
          systemd_socket = lib.mkIf pkgs.stdenv.hostPlatform.isLinux true;
        };
        output = {
          enabled = true;
          max_disk_usage = "512MiB";
          command_filter = [
            "^\\s*(cd\\s+\\S+\\s*(&&|;)\\s*)?(cat|bat|head|tail|nl|less|sed\\s+-[a-zA-Z]*n[a-zA-Z]*)\\s[^;&|\\n]*$"
          ];
        };
        search_mode = "daemon-fuzzy";
        search_mode_shell_up_key_binding = "prefix";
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
        database = "/var/lib/${state}/atuin.db";

        # Owner account registers once, and later boots reset only its password
        ownerAccount = pkgs.writeShellApplication {
          name = "atuin-owner-account";
          runtimeInputs = [ atuin.package ];
          text = ''
            password="$CREDENTIALS_DIRECTORY/password"
            atuin-server admin user set-password ${lib.escapeShellArg owner} <"$password" \
              || exec atuin-server admin user create --email ${lib.escapeShellArg "${owner}@users.noreply.github.com"} ${lib.escapeShellArg owner} <"$password"
          '';
        };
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
            uri = "sqlite://${database}";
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
            ExecStartPre = [ (lib.getExe ownerAccount) ];
            StateDirectory = state;
            Restart = "on-failure";
            RestartSec = "5s";
          };
        };

        # --- [VACUUM]

        # atuin-server never vacuums, so a daily pass frees pages of deleted records, running as the server's dynamic user to share its state directory mapping
        systemd.services.atuin-vacuum = {
          description = "Vacuum the atuin server database";
          startAt = "daily";
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe pkgs.sqlite} -cmd '.timeout 60000' ${database} VACUUM 'PRAGMA wal_checkpoint(TRUNCATE)'";
            DynamicUser = true;
            User = "atuin";
            StateDirectory = state;
            Nice = 19;
            IOSchedulingClass = "idle";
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
        zshTermGuard,
        ...
      }:
      let
        atuinPkg = config.programs.atuin.package;
        atuin = lib.getExe atuinPkg;
        # Session id and proxy probe read no configuration, so each shell start skips the wrapper
        bare = lib.getExe atuinPkg.configuration.package;
        probe = lib.escapeShellArg "${bare} __internal pty-proxy-active";

        # --- [ZSH_INIT_SCRIPT]

        # Probe and exec name the same closure, as the probe exists to prove the exec target runs
        ptyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
          ATUIN_CONFIG_DIR=${lib.escapeShellArg atuinPkg.ATUIN_CONFIG_DIR} ${bare} pty-proxy init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail 'atuin __internal pty-proxy-active' ${probe} \
            --replace-fail 'exec atuin pty-proxy' ${lib.escapeShellArg "exec ${atuin} pty-proxy"}
        '';
        # Daemon builds its startup index for `search.shells = "all"`, so each shell's index request changes nothing
        shellInit = zshInit "atuin-init" { } ''
          HOME="$TMPDIR" ATUIN_CONFIG_DIR=${lib.escapeShellArg atuinPkg.ATUIN_CONFIG_DIR} ${bare} init zsh > $out/init.zsh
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

        # Pinned path outlives generations in shells the proxy starts, and Atuin never creates a ~/.atuin config that shadows it
        programs.atuin = {
          enable = true;
          package = pkgs.wrapped.atuin.wrap {
            env.ATUIN_CONFIG_DIR = lib.mkForce "${config.xdg.configHome}/atuin";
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
                # Atuin's built-in credential paths assume each tool's default home, so relocated homes name theirs
                "${sessionVariables.DOCKER_CONFIG}/config.json"
                "${sessionVariables.GNUPGHOME}/private-keys-v1.d/**"
                sessionVariables.AWS_SHARED_CREDENTIALS_FILE
                "${sessionVariables.CARGO_HOME}/credentials.toml"
                "${sessionVariables.AWS_LOGIN_CACHE_DIRECTORY}/**"
              ];
          };
          daemon.enable = true;
          forceOverwriteSettings = true;
        };

        # --- [CONFIG_FILES]

        xdg.configFile = {
          "atuin/config.toml".source = lib.mkForce "${atuinPkg.ATUIN_CONFIG_DIR}/config.toml";
          "atuin/themes/${config.local.theme.name}.toml".source =
            "${atuinPkg.ATUIN_CONFIG_DIR}/themes/${config.local.theme.name}.toml";
        };

        # --- [LAUNCHD]

        # Builds that saturate the machine must not throttle the daemon each preexec hook waits on
        launchd.agents.atuin-daemon.config.ProcessType = lib.mkForce "Interactive";

        # --- [ZSH_INIT]

        programs.zsh = {
          # Atuin refuses the proxy under -c or non-interactive harnesses, but only after starting a process to ask
          envExtra = lib.mkOrder zshOrder.env.atuinPtyProxy ''
            if ${zshTermGuard}; then source ${ptyProxyInit}/init.zsh; fi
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
