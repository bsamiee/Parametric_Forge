{
  launchdJob,
  siteOptions,
  ...
}:
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host user;
        inherit (config.local.site) hosts;

        # --- [SFTP_REMOTES]

        sftpRemotes =
          hosts
          |> lib.filterAttrs (_: peer: peer.rcloneSftp or false)
          |> lib.concatMapAttrs (
            name: _:
            let
              remote = "RCLONE_CONFIG_${lib.toUpper name}";
            in
            {
              "${remote}_TYPE" = "sftp";
              # rclone keeps whole-filesystem access while interactive logins land on the user
              "${remote}_SSH" = "ssh root@${name}";
            }
          );

        # --- [XDG_LAYOUT]

        xdg = lib.mapAttrs (_: path: "${host.homeDir}/${path}") {
          configHome = ".config";
          cacheHome = ".cache";
          dataHome = ".local/share";
          stateHome = ".local/state";
          binHome = ".local/bin";
        };

        # --- [TOOL_PATHS]

        buildbrokerBin = "${xdg.dataHome}/buildbroker/bin";
        cargoHome = "${host.homeDir}/.cargo";
        bashHistory = "${xdg.stateHome}/bash/history";
        gamDir = "${xdg.configHome}/gam";
        gam = {
          dir = gamDir;
          serviceAccountFile = "${gamDir}/oauth2service.json";
        };
        # Linux hosts read install-placed machine secrets from one root-owned directory wheel reads
        machineSecrets = lib.mapNullable (dir: {
          inherit dir;
          opServiceAccount = "${dir}/op-service-account";
          tailscaleAuthKey = "${dir}/tailscale-auth-key";
          rootPassword = "${dir}/root-password";
        }) (if pkgs.stdenv.hostPlatform.isLinux then "/var/lib/secrets" else null);
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.env =
          let
            derived =
              type: default:
              lib.mkOption {
                inherit type default;
                readOnly = true;
              };
            rows = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = { };
            };
            stringRecord =
              fields:
              lib.types.submodule {
                options = lib.genAttrs fields (_: lib.mkOption { type = lib.types.str; });
              };
          in
          {
            xdg = derived (stringRecord [
              "configHome"
              "cacheHome"
              "dataHome"
              "stateHome"
              "binHome"
            ]) xdg;
            # First on PATH in every session, outside pathEntries, whose block zsh places after mise and dev shells
            buildbrokerBin = derived lib.types.str buildbrokerBin;
            cargoHome = derived lib.types.str cargoHome;
            bashHistory = derived lib.types.str bashHistory;
            gam = derived (stringRecord [
              "dir"
              "serviceAccountFile"
            ]) gam;
            machineSecrets = derived (lib.types.nullOr (stringRecord [
              "dir"
              "opServiceAccount"
              "tailscaleAuthKey"
              "rootPassword"
            ])) machineSecrets;
            # Root shells source the system environment too, so its rows name no home path
            systemEnv = rows;
            userEnv = rows;
            sharedEnv = lib.mkOption {
              type = lib.types.attrsOf lib.types.str;
              default = config.local.env.systemEnv // config.local.env.userEnv;
              defaultText = lib.literalMD "merged system and user environment";
              readOnly = true;
            };
            pathEntries = lib.mkOption {
              type = lib.types.listOf lib.types.str;
              default = [ ];
            };
          };

        # --- [DEFINITIONS]

        config.local.env = {

          # --- [SYSTEM_ENV]

          systemEnv = sftpRemotes // {

            # --- [PAGER]

            LESS = "-RFX";

            # --- [SERVICE_CLIENTS]

            GOG_ACCOUNT = "personal";
            GOG_KEYRING_BACKEND = "file";
            GOG_AUTO_JSON = "1";
            AWS_REGION = "us-east-1";
            AWS_PAGER = "";
            AWS_CLI_SESSION_ID_DISABLED = "true";
            AWS_CLI_AGENT_TOOLKIT_HINT_DISABLED = "true";
            CLOUDSDK_CORE_DISABLE_USAGE_REPORTING = "true";
            CLOUDSDK_CORE_DISABLE_PROMPTS = "1";
            DOCTL_NO_UPDATE_CHECK = "1";
            DOCTL_DISABLE_DEVICE_ID = "1";
            DOPPLER_ENABLE_VERSION_CHECK = "false";
            GH_NO_UPDATE_NOTIFIER = "1";
            GH_NO_EXTENSION_UPDATE_NOTIFIER = "1";
            HIGGSFIELD_NO_UPDATE_CHECK = "1";
            HIGGSFIELD_DISABLE_TELEMETRY = "1";
            HOSTINGER_FORMAT = "json";
            HOSTINGER_NO_INPUT = "true";
            OP_FORMAT = "json";
            OP_ISO_TIMESTAMPS = "true";
            OFFICECLI_SKIP_UPDATE = "1";
            OFFICECLI_NO_AUTO_INSTALL = "1";
            OFFICECLI_RESIDENT_FLUSH = "each";
            npm_config_update_notifier = "false";
            NO_UPDATE_NOTIFIER = "1";
            POWERSHELL_UPDATECHECK = "Off";
            CODERABBIT_CLI_DISABLE_AUTO_UPDATE = "true";
            RIVE_ANALYTICS = "0";
            TSCLI_OUTPUT = "json";
            __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS = host.fqdn;

            # --- [RCLONE]

            RCLONE_ASK_PASSWORD = "false";
            RCLONE_USE_JSON_LOG = "true";
            RCLONE_ONEDRIVE_DELTA = "true";
            RCLONE_SFTP_SHELL_TYPE = "unix";
            RCLONE_SFTP_MD5SUM_COMMAND = "md5sum";
            RCLONE_SFTP_SHA1SUM_COMMAND = "sha1sum";
            RCLONE_SFTP_KNOWN_HOSTS_FILE = "none";
            RCLONE_CONFIG_B2_TYPE = "b2";
            RCLONE_CONFIG_R2_TYPE = "s3";
            RCLONE_CONFIG_R2_PROVIDER = "Cloudflare";
            RCLONE_CONFIG_R2_REGION = "auto";
            RCLONE_CONFIG_DRIVE_WORK_TYPE = "drive";
            RCLONE_CONFIG_DRIVE_WORK_IMPERSONATE = user.workEmail;

            # --- [VERSION_CONTROL]

            GIT_CONFIG_NOSYSTEM = "1";

            # --- [VIDEO]

            VLC_MISSING_FONTS = "error";

            # --- [GIS]

            PROJ_NETWORK = "ON";

            # --- [TOOLCHAINS]

            PULUMI_SKIP_UPDATE_CHECK = "true";
            VCPKG_DISABLE_METRICS = "1";

            # --- [DIAGNOSTICS]

            RUST_BACKTRACE = "1";
            RUST_LIB_BACKTRACE = "0";
          };

          # --- [USER_ENV]

          userEnv = {

            # --- [XDG]

            XDG_CONFIG_HOME = xdg.configHome;
            XDG_CACHE_HOME = xdg.cacheHome;
            XDG_DATA_HOME = xdg.dataHome;
            XDG_STATE_HOME = xdg.stateHome;
            XDG_BIN_HOME = xdg.binHome;

            # --- [SERVICE_CLIENTS]

            GAMCFGDIR = gam.dir;
            npm_config_cache = "${xdg.cacheHome}/npm";
            CR_CLI_LOG_FILE = "${xdg.stateHome}/coderabbit/cli.log";
            REGCTL_CONFIG = "${xdg.configHome}/regctl/config.json";
            NOTEBOOKLM_HOME = "${xdg.dataHome}/notebooklm";
            COPILOT_HOME = "${xdg.dataHome}/copilot";

            # --- [RCLONE]

            RCLONE_CACHE_DIR = "${xdg.cacheHome}/rclone";
            RCLONE_CONFIG_DRIVE_WORK_SERVICE_ACCOUNT_FILE = gam.serviceAccountFile;

            # --- [IMAGE]

            CZKAWKA_CONFIG_PATH = "${xdg.configHome}/czkawka";
            CZKAWKA_CACHE_PATH = "${xdg.cacheHome}/czkawka";

            # --- [VIDEO]

            AB_AV1_TEMP_DIR = "${xdg.cacheHome}/ab-av1";

            # --- [DOCUMENTS]

            TYPST_PACKAGE_PATH = "${xdg.dataHome}/typst/packages";
            TYPST_PACKAGE_CACHE_PATH = "${xdg.cacheHome}/typst/packages";
            PDFCPU_CONFIG_ROOT = xdg.configHome;

            # --- [TOOLCHAINS]

            CARGO_INSTALL_ROOT = dirOf xdg.binHome;
            DYLINT_DRIVER_PATH = "${xdg.cacheHome}/dylint/drivers";
            MPLCONFIGDIR = "${xdg.cacheHome}/matplotlib";
            DRJIT_CACHE_DIR = "${xdg.cacheHome}/drjit";
            DOCKER_CONFIG = "${xdg.configHome}/docker";
            GEM_SPEC_CACHE = "${xdg.cacheHome}/gem/specs";
            PIXI_HOME = "${xdg.dataHome}/pixi";
            PULUMI_HOME = "${xdg.dataHome}/pulumi";
            MCP_REMOTE_CONFIG_DIR = "${xdg.stateHome}/mcp-auth";
          };
        };

        # --- [ENVIRONMENT]

        config.environment.variables = config.local.env.systemEnv;

        # --- [SHELL]

        # sudo keeps HOME, so the user's ZDOTDIR and history file stay out of root shells by EUID
        config.programs = {
          zsh = {
            enableCompletion = false;
            promptInit = "";
            shellInit = ''
              (( ! EUID )) || [[ -n ''${ZDOTDIR-} || ! -d ''${XDG_CONFIG_HOME:-$HOME/.config}/zsh ]] || export ZDOTDIR="''${XDG_CONFIG_HOME:-$HOME/.config}/zsh"
            '';
          };
          bash.interactiveShellInit = ''
            if (( EUID )) && [[ $HOME == ${lib.escapeShellArg host.homeDir} ]]; then
              ${lib.optionalString host.homeManager ''
                sessionVars=${lib.escapeShellArg "${config.home-manager.users.${host.user}.home.profileDirectory}/etc/profile.d/hm-session-vars.sh"}
                [[ ! -r $sessionVars ]] || . "$sessionVars"
              ''}
              HISTFILE=${lib.escapeShellArg bashHistory}
            fi
          '';
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) env host;

        # --- [PATH_ENTRIES]

        pathEntries = [
          "${env.cargoHome}/bin"
        ]
        ++ lib.optional (host.profileDir != null) "${host.profileDir}/bin"
        ++ [
          # Holds the native agent installs, which the profile's launchers run
          env.xdg.binHome
          "/run/current-system/sw/bin"
          "${config.homebrew.prefix}/bin"
          "/usr/local/bin"
          "/System/Cryptexes/App/usr/bin"
          "/usr/bin"
          "/bin"
          "/usr/sbin"
          "/sbin"
        ];
      in
      {

        # --- [DEFINITIONS]

        local.env = {
          inherit pathEntries;
          systemEnv = {

            # --- [LOCALE]

            # NixOS exports LANG from i18n.defaultLocale
            LANG = "en_US.UTF-8";

            # --- [SERVICE_CLIENTS]

            ASC_TELEMETRY_DISABLED = "1";
            PDFM_MCP_TELEMETRY_DISABLED = "true";
            PYMOBILEDEVICE3_NATIVE = "1";
          };
        };

        # --- [ENVIRONMENT]

        environment = {
          profiles = lib.mkForce [
            "/etc/profiles/per-user/$USER"
            "/run/current-system/sw"
          ];
          shells = [ host.shell ];
          systemPath = lib.mkForce env.pathEntries;
          etc.paths = {
            text = lib.concatLines env.pathEntries;
            knownSha256Hashes = [ "b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5" ];
          };
        };

        # --- [ZSH]

        programs.zsh.enableBashCompletion = false;

        # --- [USER_SESSION]

        system.activationScripts.postActivation.text = ''
          /bin/launchctl config user path ${lib.escapeShellArg config.environment.systemPath} >/dev/null
        '';
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.base = {

      # --- [ZSH]

      programs.zsh = {
        enable = true;
        enableLsColors = false;
      };

      # --- [ENVIRONMENT]

      # Base turns zsh enableCompletion off, which on NixOS also drops this link
      environment.pathsToLink = [ "/share/zsh" ];
      environment.localBinInPath = true;
    };

    # --- [HOME_MANAGER_BASE] ------------------------------------------------------------

    homeManager.base =
      {
        config,
        lib,
        osConfig,
        ...
      }:
      let
        inherit (osConfig.local) env;
      in
      {

        # --- [OPTIONS]

        options.local.directories = lib.mkOption {
          type = lib.types.attrsOf (lib.types.listOf lib.types.str);
          default = { };
        };

        # --- [DEFINITIONS]

        config.local.directories."755" = [
          env.sharedEnv.DYLINT_DRIVER_PATH
          (dirOf env.bashHistory)
        ];

        # --- [XDG]

        config.xdg = env.xdg // {
          enable = true;
        };
        config.home.preferXdgDirectories = true;

        # --- [SESSION_VARIABLES]

        config.home.sessionVariables = env.userEnv;
        # pam_env rejects values holding a bare '@', so the user manager takes sharedEnv from here
        config.systemd.user.sessionVariables = env.sharedEnv;

        # --- [DIRECTORIES]

        config.home.activation.directories =
          lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ]
            (
              config.local.directories
              |> lib.filterAttrs (_: dirs: dirs != [ ])
              |> lib.concatMapAttrsStringSep "\n" (
                mode: dirs: "run install -d -m ${mode} ${lib.escapeShellArgs dirs}"
              )
            );
      };

    # --- [HOME_MANAGER_DARWIN] ----------------------------------------------------------

    homeManager.darwin =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (osConfig.local) env;
        inherit (config.local) host secrets;

        # --- [GUI_ENV]

        expandUser = lib.replaceStrings [ "$USER" ] [ config.home.username ];
        osEnv = lib.mapAttrs (_: expandUser) osConfig.environment.variables;
        # The shell expands a value holding $ when it sources it, which launchctl setenv never does
        rows =
          osEnv
          // lib.filterAttrs (
            _: value: value != null && !lib.hasInfix "$" (toString value)
          ) config.home.sessionVariables
          // {
            PATH = lib.concatStringsSep ":" ([ env.buildbrokerBin ] ++ env.pathEntries);
            SSH_AUTH_SOCK = secrets.sshAgentSocket;
            NIX_PROFILES =
              osConfig.environment.profiles
              |> lib.reverseList
              |> map expandUser
              |> lib.concatStringsSep " ";
          };
        rowNames = pkgs.writeText "gui-env-names" (
          lib.concatLines (lib.attrNames rows ++ secrets.cacheNames)
        );
        guiEnv = pkgs.writeShellApplication {
          name = "gui-env";
          excludeShellChecks = [ "SC1091" ];
          text = ''
            ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
            pairs=(${
              rows
              |> lib.concatMapAttrsStringSep " " (
                name: value: "${lib.escapeShellArg name} ${lib.escapeShellArg value}"
              )
            })
            cleared=()

            unset ${lib.escapeShellArgs secrets.cacheNames}
            [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || . ${lib.escapeShellArg secrets.sessionCache}
            for k in ${lib.escapeShellArgs secrets.cacheNames}; do
              if [[ -n ''${!k-} ]]; then pairs+=("$k" "''${!k}"); else cleared+=("$k"); fi
            done
            mapfile -t -O "''${#cleared[@]}" cleared < <(/usr/bin/grep -vxF -f ${rowNames} "$ledger" 2>/dev/null)

            /bin/launchctl setenv "''${pairs[@]}"
            (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
            /bin/mkdir -p "''${ledger%/*}"
            /bin/cp -f ${rowNames} "$ledger"
          '';
        };
      in
      {

        # --- [OPTIONS]

        options.launchd.agents = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule (
              { name, ... }:
              {
                config.config.EnvironmentVariables = lib.mkIf (name != "gui-env") (
                  lib.mapAttrs (_: lib.mkDefault) rows
                );
              }
            )
          );
        };

        # --- [SESSION_VARIABLES]

        config.home.sessionVariables.TERMINFO_DIRS = osEnv.TERMINFO_DIRS;

        # --- [LAUNCHD]

        config.launchd.agents.gui-env = {
          enable = true;
          config = launchdJob {
            name = "gui-env";
            argv = [ (lib.getExe guiEnv) ];
            inherit (host) logDir;
            extra.RunAtLoad = true;
          };
        };
      };
  };
}
