{ config, lib, ... }:
let

  # --- [SFTP_REMOTES] -------------------------------------------------------------------

  sftpRemotes =
    config.local.hosts
    |> lib.filterAttrs (_: host: host.rcloneSftp)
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
in
{
  flake.modules.generic.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;

      # --- [XDG_LAYOUT] -----------------------------------------------------------------

      xdg = lib.mapAttrs (_: path: "${host.homeDir}/${path}") {
        configHome = ".config";
        cacheHome = ".cache";
        dataHome = ".local/share";
        stateHome = ".local/state";
        binHome = ".local/bin";
      };

      # --- [TOOL_PATHS] -----------------------------------------------------------------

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

      # --- [DOTNET] ---------------------------------------------------------------------

      withDotnet = !host.isVps;
      dotnetSdk = pkgs.dotnetCorePackages.combinePackages [
        pkgs.dotnetCorePackages.sdk_11_0-bin
        pkgs.dotnetCorePackages.sdk_10_0-bin
      ];
      dotnetRoot = "${dotnetSdk}/share/dotnet";
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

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
          dotnetSdk = derived lib.types.package dotnetSdk;
          dotnetRoot = derived lib.types.str dotnetRoot;
          # Root shells source the system environment too, so its rows name no home path
          systemEnv = rows;
          userEnv = rows;
          sharedEnv = derived (lib.types.attrsOf lib.types.str) (
            config.local.env.systemEnv // config.local.env.userEnv
          );
          pathEntries = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
        };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.env = {

        # --- [SYSTEM_ENV]

        systemEnv =

          # --- [SFTP_REMOTES]

          sftpRemotes

          # --- [DOTNET]

          // lib.optionalAttrs withDotnet {
            DOTNET_ROOT = dotnetRoot;
            DOTNET_CLI_TELEMETRY_OPTOUT = "1";
            DOTNET_GENERATE_ASPNET_CERTIFICATE = "false";
            DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = "false";
          }
          // {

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

      # --- [ENVIRONMENT] ----------------------------------------------------------------

      config.environment =
        let
          dotnetArch =
            pkgs.stdenv.hostPlatform.system
            |> pkgs.dotnetCorePackages.systemToDotnetRid
            |> lib.splitString "-"
            |> lib.last;
        in
        {
          variables = config.local.env.systemEnv;
          etc."dotnet/install_location_${dotnetArch}" = lib.mkIf withDotnet { text = "${dotnetRoot}\n"; };
        };

      # --- [SHELL] ----------------------------------------------------------------------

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
            sessionVars=${lib.escapeShellArg "${config.home-manager.users.${host.user}.home.profileDirectory}/etc/profile.d/hm-session-vars.sh"}
            [[ ! -r $sessionVars ]] || . "$sessionVars"
            HISTFILE=${lib.escapeShellArg bashHistory}
          fi
        '';
      };
    };
}
