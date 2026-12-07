{ config, ... }:
let
  inherit (config.local) fleet;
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
      home = host.homeDir;

      # --- [XDG_LAYOUT] -----------------------------------------------------------------
      xdg = {
        configHome = "${home}/.config";
        cacheHome = "${home}/.cache";
        dataHome = "${home}/.local/share";
        stateHome = "${home}/.local/state";
      };
      localRoot = "${home}/.local";
      dotnetSdk = pkgs.dotnetCorePackages.combinePackages [
        pkgs.dotnetCorePackages.sdk_11_0-bin
        pkgs.dotnetCorePackages.sdk_10_0-bin
      ];

      # --- [EDITOR] ---------------------------------------------------------------------
      editorPkg =
        if host.hasGui then pkgs.writeShellScriptBin "code-wait" ''exec code --wait "$@"'' else pkgs.nano;
      editorName = editorPkg.meta.mainProgram or editorPkg.name;

      # --- [PORTABLE_ENV] ---------------------------------------------------------------
      sftpRemotes =
        lib.concatMapAttrs
          (
            name: value:
            lib.genAttrs' fleet.rcloneRemotes (
              remote: lib.nameValuePair "RCLONE_CONFIG_${lib.toUpper remote}_${name}" (value remote)
            )
          )
          {
            TYPE = _: "sftp";
            SSH = remote: "ssh ${remote}";
            KNOWN_HOSTS_FILE = _: "none";
          };
      portableEnv =
        sftpRemotes
        // lib.optionalAttrs (user != null) {
          RCLONE_CONFIG_DRIVE_WORK_IMPERSONATE = user.workEmail;
        }
        // lib.optionalAttrs (host.kind != "nixos-vps") {
          DOTNET_ROOT = config.local.env.dotnetRoot;
        }
        // {
          # --- [LOCALE_XDG]
          LANG = "en_US.UTF-8";
          XDG_CONFIG_HOME = xdg.configHome;
          XDG_CACHE_HOME = xdg.cacheHome;
          XDG_DATA_HOME = xdg.dataHome;
          XDG_STATE_HOME = xdg.stateHome;

          # --- [EDITOR_PAGER]
          EDITOR = editorName;
          VISUAL = editorName;
          PAGER = "less";
          LESS = "-RFX";

          # --- [NIX]
          NH_ELEVATION_STRATEGY = "passwordless";
          NH_NO_CHECKS = "1";

          # --- [SERVICE_CLIENTS]
          GOG_ACCOUNT = "personal";
          GOG_KEYRING_BACKEND = "file";
          GOG_AUTO_JSON = "1";
          GAMCFGDIR = "${xdg.configHome}/gam";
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
          CF_SEND_TELEMETRY = "false";
          npm_config_cache = "${xdg.cacheHome}/npm";
          npm_config_update_notifier = "false";
          NO_UPDATE_NOTIFIER = "1";
          POWERSHELL_UPDATECHECK = "Off";
          CODERABBIT_CLI_DISABLE_AUTO_UPDATE = "true";
          CR_CLI_LOG_FILE = "${xdg.stateHome}/coderabbit/cli.log";
          RIVE_ANALYTICS = "0";
          REGCTL_CONFIG = "${xdg.configHome}/regctl/config.json";
          NOTEBOOKLM_HOME = "${xdg.dataHome}/notebooklm";
          COPILOT_HOME = "${xdg.dataHome}/copilot";
          RCLONE_ASK_PASSWORD = "false";
          RCLONE_CACHE_DIR = "${xdg.cacheHome}/rclone";
          RCLONE_USE_JSON_LOG = "true";
          RCLONE_ONEDRIVE_DELTA = "true";
          RCLONE_SFTP_SHELL_TYPE = "unix";
          RCLONE_SFTP_MD5SUM_COMMAND = "md5sum";
          RCLONE_SFTP_SHA1SUM_COMMAND = "sha1sum";
          RCLONE_CONFIG_B2_TYPE = "b2";
          RCLONE_CONFIG_R2_TYPE = "s3";
          RCLONE_CONFIG_R2_PROVIDER = "Cloudflare";
          RCLONE_CONFIG_R2_REGION = "auto";
          RCLONE_CONFIG_DRIVE_WORK_TYPE = "drive";
          RCLONE_CONFIG_DRIVE_WORK_SERVICE_ACCOUNT_FILE = "${xdg.configHome}/gam/oauth2service.json";
          TSCLI_OUTPUT = "json";
          __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS = host.fqdn;

          # --- [VERSION_CONTROL]
          GIT_CONFIG_NOSYSTEM = "1";
          GIT_LFS_SET_LOCKABLE_READONLY = "0";

          # --- [MEDIA_FONTS_DATA]
          TYPST_PACKAGE_PATH = "${xdg.dataHome}/typst/packages";
          TYPST_PACKAGE_CACHE_PATH = "${xdg.cacheHome}/typst/packages";
          VLC_MISSING_FONTS = "error";
          EXIFTOOL_HOME = "${xdg.configHome}/exiftool";
          CZKAWKA_CONFIG_PATH = "${xdg.configHome}/czkawka";
          CZKAWKA_CACHE_PATH = "${xdg.cacheHome}/czkawka";
          PDFCPU_CONFIG_ROOT = xdg.configHome;
          AB_AV1_TEMP_DIR = "${xdg.cacheHome}/ab-av1";
          PROJ_NETWORK = "ON";
          BLENDER_SYSTEM_SCRIPTS = "${xdg.dataHome}/blender/scripts";

          # --- [TOOLCHAINS]
          CARGO_INSTALL_ROOT = localRoot;
          DYLINT_DRIVER_PATH = "${xdg.cacheHome}/dylint/drivers";
          MPLCONFIGDIR = "${xdg.cacheHome}/matplotlib";
          DRJIT_CACHE_DIR = "${xdg.cacheHome}/drjit";
          DOCKER_CONFIG = "${xdg.configHome}/docker";
          GEM_SPEC_CACHE = "${xdg.cacheHome}/gem/specs";
          PIXI_HOME = "${xdg.dataHome}/pixi";
          PULUMI_HOME = "${xdg.dataHome}/pulumi";
          PULUMI_SKIP_UPDATE_CHECK = "true";
          MCP_STORAGE_DIR = "${xdg.stateHome}/mcp-inspector";
          MCP_CATALOG_PATH = "${xdg.configHome}/mcp-inspector/mcp.json";
          MCP_REMOTE_CONFIG_DIR = "${xdg.stateHome}/mcp-auth";
          DOTNET_CLI_TELEMETRY_OPTOUT = "1";
          DOTNET_GENERATE_ASPNET_CERTIFICATE = "false";
          DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = "false";
          VCPKG_DISABLE_METRICS = "1";

          # --- [DIAGNOSTICS]
          RUST_BACKTRACE = "1";
          RUST_LIB_BACKTRACE = "0";
        };

      # --- [SESSION_ENV] ----------------------------------------------------------------
      sessionEnv = {
        BAT_PAGER = "less -K";
        MANPAGER = "bat -plman";
        SQLITE_HISTORY = "${xdg.stateHome}/sqlite/history";
        DUCKDB_HISTORY = "${xdg.stateHome}/duckdb_history";
        NODE_REPL_HISTORY = "${xdg.stateHome}/node_repl_history";
      };
    in
    {
      # --- [OPTIONS] --------------------------------------------------------------------
      options.local.env = {
        xdg = lib.mkOption {
          readOnly = true;
          type = lib.types.attrsOf lib.types.str;
          default = xdg;
        };
        editor = lib.mkOption {
          type = lib.types.package;
          default = editorPkg;
        };
        runtimeEnv = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
        };
        pathEntries = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        sharedEnv = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
        };
        sessionEnv = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { };
        };
        sshAgentSocketRel = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = host.sshAgentSocketRel;
        };
        dotnetSdk = lib.mkOption {
          readOnly = true;
          type = lib.types.package;
          default = dotnetSdk;
        };
        dotnetRoot = lib.mkOption {
          type = lib.types.str;
          default = "${dotnetSdk}/share/dotnet";
        };
      };

      config = {
        # --- [ENVIRONMENT] --------------------------------------------------------------
        local.env = {
          sharedEnv = portableEnv;
          inherit sessionEnv;
        };
        environment.variables = config.local.env.sharedEnv;

        # --- [SHELL_INIT] ---------------------------------------------------------------
        programs = {
          zsh = {
            enableCompletion = false;
            promptInit = "";
            histSize = 50000;
            histFile = "${xdg.stateHome}/zsh/history";
            shellInit = ''
              [[ -n ''${ZDOTDIR-} || ! -d ''${XDG_CONFIG_HOME:-$HOME/.config}/zsh ]] || export ZDOTDIR="''${XDG_CONFIG_HOME:-$HOME/.config}/zsh"
            '';
          };
          bash.interactiveShellInit = "HISTFILE=${xdg.stateHome}/bash/history";
        };
      };
    };
}
