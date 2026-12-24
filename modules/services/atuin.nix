{
  config,
  secretName,
  ...
}:
let
  inherit (config.local.secrets) refs;
  account = [
    "ATUIN_PASSWORD"
    "ATUIN_KEY"
  ];
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs = {
    ATUIN_PASSWORD = { };
    ATUIN_KEY = { };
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

        # --- [DEFINITIONS]

        local.listeners.atuin = [
          {
            address = atuin.host;
            inherit (atuin) port;
          }
        ];
        local.routes.atuin = { };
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
            uri = "sqlite://${database}";
          };
        };

        systemd.services.atuin = {
          environment = {
            RUST_LOG = "warn,atuin_server=info";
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
        pkgFor,
        pkgs,
        zshHasEditor,
        zshInit,
        zshOrder,
        zshTermGuard,
        ...
      }:
      let
        inherit (config.local) theme;
        inherit (theme) roles;
        atuin = lib.getExe config.programs.atuin.package;
        probe = lib.escapeShellArg "${atuin} __internal pty-proxy-active";
        configDir = pkgs.linkFarm "atuin-config" (
          lib.genAttrs' [ "config.toml" "themes/${theme.name}.toml" ] (
            file: lib.nameValuePair file config.xdg.configFile."atuin/${file}".source
          )
        );

        # --- [ZSH_INIT_SCRIPT]

        ptyProxyInit = zshInit "atuin-pty-proxy-init" { } ''
          ATUIN_CONFIG_DIR=${configDir} ${atuin} pty-proxy init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail 'atuin __internal pty-proxy-active' ${probe} \
            --replace-fail 'exec atuin pty-proxy' ${lib.escapeShellArg "exec ${atuin} pty-proxy"}
        '';
        shellInit = zshInit "atuin-init" { } ''
          HOME="$TMPDIR" ATUIN_CONFIG_DIR=${configDir} ${atuin} init zsh > $out/init.zsh
          substituteInPlace $out/init.zsh \
            --replace-fail \
              '(ATUIN_SHELL=zsh atuin __internal prepare-search-index >/dev/null 2>&1 &)' \
              "" \
            --replace-fail 'atuin __internal pty-proxy-active' ${probe} \
            --replace-fail '$(atuin uuid)' ${lib.escapeShellArg "$(${atuin} uuid)"}
        '';
      in
      {

        # --- [PACKAGES]

        programs.atuin = {
          enable = true;
          package = pkgFor "atuin";
          daemon.enable = true;
          forceOverwriteSettings = true;
          settings = {
            show_whats_new = false;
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
            sync_address = config.local.site.network.services.atuin.url;
            security.sensitive_files =
              let
                inherit (config.home) sessionVariables;
                inherit (config.xdg) configHome;
              in
              [
                "${dirOf config.local.secrets.sessionFile}/**"
                "${sessionVariables.MCP_REMOTE_CONFIG_DIR}/**"
                config.local.secrets.gamServiceAccount
                "${configHome}/doppler/**"
                "${configHome}/rclone/**"
                "${sessionVariables.DOCKER_CONFIG}/config.json"
                "${sessionVariables.GNUPGHOME}/private-keys-v1.d/**"
                sessionVariables.AWS_SHARED_CREDENTIALS_FILE
                "${sessionVariables.CARGO_HOME}/credentials.toml"
                "${sessionVariables.AWS_LOGIN_CACHE_DIRECTORY}/**"
              ];
          };
          themes.${theme.name} = {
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

        # --- [ACTIVATION]

        programs.onepassword-secrets.secrets = lib.genAttrs' account (
          name: lib.nameValuePair (secretName name) { reference = refs.${name}.ref; }
        );
        local.activationStamps.atuinLogin.key = lib.concatMapStrings (name: refs.${name}.ref) account;
        home.activation.atuinLogin = lib.hm.dag.entryAfter [ "retrieveOpnixSecrets" ] ''
          run ${atuin} logout
          ${
            lib.concatMapStringsSep " "
              (
                { name, variable }:
                ''${variable}="$(<${config.programs.onepassword-secrets.secretPaths.${secretName name}})"''
              )
              (
                lib.zipListsWith (name: variable: { inherit name variable; }) account [
                  "ATUIN_PASSWORD"
                  "ATUIN_ENCRYPTION_KEY"
                ]
              )
          } run ${atuin} login --username ${config.local.site.network.github.owner}
          ${lib.optionalString pkgs.stdenv.hostPlatform.isLinux "run systemctl --user try-restart atuin-daemon.service || :"}
        '';
        local.activationStamps.atuinAgentHistory = lib.mkIf config.programs.claude-code.enable {
          key = "${config.programs.atuin.package}:${builtins.toJSON config.programs.claude-code.settings}";
          existPaths = [ "${config.programs.claude-code.configDir}/settings.json" ];
        };
        home.activation.atuinAgentHistory = lib.mkIf config.programs.claude-code.enable (
          lib.hm.dag.entryAfter [ "claudeCodeSettings" ] ''
            run ${config.home.profileDirectory}/bin/atuin setup --only --agent-history
          ''
        );

        # --- [LAUNCHD]

        launchd.agents.atuin-daemon.config.ProcessType = lib.mkForce "Interactive";

        # --- [ZSH_INIT]

        programs.zsh = {
          envExtra = lib.mkOrder zshOrder.env.atuinPtyProxy ''
            if ${zshTermGuard} && [[ ''${TERM_PROGRAM-} != t3code ]]; then source ${ptyProxyInit}/init.zsh; fi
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
