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

        systemd.services."home-manager-${config.local.host.user}" = lib.mkIf config.local.host.homeManager {
          wants = [ "atuin.service" ];
          after = [ "atuin.service" ];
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
        osConfig,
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
        atuin = lib.getExe config.programs.atuin.package;
        server = osConfig.services.atuin or { };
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
          settings =
            theme.render ./atuin.toml
            // {
              output = {
                enabled = true;
                max_disk_usage = "512MiB";
                command_filter = [
                  "^\\s*(cd\\s+\\S+\\s*(&&|;)\\s*)?(cat|bat|head|tail|nl|less|sed\\s+-[a-zA-Z]*n[a-zA-Z]*)\\s[^;&|\\n]*$"
                ];
              };
              search_mode = "daemon-fuzzy";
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
            }
            // lib.optionalAttrs (server.enable or false) {
              sync_address = "http://${server.host}:${toString server.port}${server.path}";
            };
          themes.${theme.name} = theme.render ./atuin-theme.toml;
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
