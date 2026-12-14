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
        # Linux daemons take the systemd user socket; Darwin uses launchd (`--force`), so shell autostart stays off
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
            ExecStartPre = [ (lib.getExe ownerAccount) ];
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
        atuinPkg = config.programs.atuin.package;
        atuin = lib.getExe atuinPkg;
        # Session id and proxy probe read no configuration, so each shell start skips the wrapper
        bare = lib.getExe atuinPkg.configuration.package;
        probe = lib.escapeShellArg "${bare} __internal pty-proxy-active";
        nonInteractiveGuard = lib.concatMapStrings (
          v: "\${${v}-}"
        ) config.local.shell.nonInteractiveEnvVars;
        # Pure-Zsh RFC 9562 simple UUIDv7 (0 forks vs 22.4ms bare atuin uuid spawn)
        pureZshUuidv7 = "() { zmodload -F zsh/datetime p:EPOCHREALTIME; local _t=$EPOCHREALTIME _ms; _ms=\${_t#*.}; printf -v ATUIN_SESSION '%012x7%03x%04x%04x%04x%04x' $(( \${_t%.*} * 1000 + 10#\${_ms[1,3]} )) $(( RANDOM & 0xfff )) $(( 0x8000 | (RANDOM & 0x3fff) )) $(( ((RANDOM << 1) | (RANDOM & 1)) & 0xffff )) $(( ((RANDOM << 1) | (RANDOM & 1)) & 0xffff )) $(( ((RANDOM << 1) | (RANDOM & 1)) & 0xffff )); export ATUIN_SESSION; }";

        # --- [ZSH_INIT_SCRIPT]

        # Probe and exec name the same closure; exporting __atuin_pty_proxy_owns_tty=1 skips the inner shell's duplicate probe
        ptyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
          ATUIN_CONFIG_DIR=${lib.escapeShellArg atuinPkg.ATUIN_CONFIG_DIR} ${bare} pty-proxy init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail 'atuin __internal pty-proxy-active' ${probe} \
            --replace-fail 'exec atuin pty-proxy' ${lib.escapeShellArg "export __atuin_pty_proxy_owns_tty=1; exec ${atuin} pty-proxy"}
        '';
        shellInit = zshInit "atuin-init" { } ''
          HOME="$TMPDIR" ATUIN_CONFIG_DIR=${lib.escapeShellArg atuinPkg.ATUIN_CONFIG_DIR} ${bare} init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail \
              '(ATUIN_SHELL=zsh atuin __internal prepare-search-index >/dev/null 2>&1 &)' \
              "" \
            --replace-fail 'atuin __internal pty-proxy-active' ${probe} \
            --replace-fail 'export ATUIN_SESSION=$(atuin uuid)' ${lib.escapeShellArg pureZshUuidv7}
        '';
      in
      {
        imports = [ siteOptions ];

        # --- [DEFINITIONS]

        # Reclaim WAL/freelist bloat across SQLite stores and clear obsolete thread capture databases
        local.redeploy.cleaners.atuin.command = ''
          atuin_data=${lib.escapeShellArg "${config.xdg.dataHome}/atuin"}
          rm -f -- "$atuin_data"/threads.db{,-shm,-wal}
          for db in "$atuin_data"/{history,records,kv,scripts,meta}.db; do
            [[ ! -f $db ]] || ${lib.getExe pkgs.sqlite} -ifexists "$db" '.timeout 5000' 'PRAGMA wal_checkpoint(TRUNCATE); VACUUM;' >/dev/null
          done
        '';

        # --- [PACKAGES]

        # Stable XDG ATUIN_CONFIG_DIR prevents long-lived panes from pinning garbage-collected /nix/store generation paths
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
                "${sessionVariables.DOCKER_CONFIG}/config.json"
                "${sessionVariables.GNUPGHOME}/private-keys-v1.d/**"
                "${sessionVariables.AWS_CLI_CACHE_DIR}/**"
              ];
          };
          daemon.enable = true;
        };

        # --- [CONFIG_FILES]

        xdg.configFile = {
          "atuin/config.toml" = {
            source = lib.mkForce "${atuinPkg.ATUIN_CONFIG_DIR}/config.toml";
            force = lib.mkForce true;
          };
          "atuin/themes/${config.local.theme.name}.toml" = {
            source = "${atuinPkg.ATUIN_CONFIG_DIR}/themes/${config.local.theme.name}.toml";
            force = lib.mkForce true;
          };
        };

        # --- [LAUNCHD]

        # --force takes over any stray daemon; builds that saturate the machine must not throttle interactive preexec hooks
        launchd.agents.atuin-daemon.config.ProcessType = lib.mkForce "Interactive";
        launchd.agents.atuin-daemon.config.ProgramArguments = lib.mkForce [
          atuin
          "daemon"
          "start"
          "--force"
        ];

        # --- [ZSH_INIT]

        programs.zsh = {
          # Atuin refuses the proxy under -c or non-interactive harnesses, but only after starting a process to ask
          envExtra = lib.mkOrder zshOrder.env.atuinPtyProxy ''
            [[ ! -o interactive || ! -t 0 || ! -t 1 || -n ''${ZSH_EXECUTION_STRING+x} || ''${TERM-} == (dumb|linux)${
              lib.optionalString (nonInteractiveGuard != "") " || -n ${nonInteractiveGuard}"
            } ]] || source ${ptyProxyInit}/init.zsh
          '';
          initContent = lib.mkOrder zshOrder.atuin ''
            if ${zshHasEditor}; then
              [[ -z ''${ATUIN_PTY_PROXY_FAILED-} ]] || unset __atuin_pty_proxy_owns_tty
              source ${shellInit}/init.zsh
              [[ -z ''${__atuin_pty_proxy_owns_tty+x} ]] || typeset +x __atuin_pty_proxy_owns_tty
              ZSH_AUTOSUGGEST_STRATEGY=(history)
            fi
          '';
        };
      };
  };
}
