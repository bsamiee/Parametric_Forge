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
        "${remote}_SSH" = "ssh ${name}";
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

      cargoHome = "${host.homeDir}/.cargo";
      bashHistory = "${xdg.stateHome}/bash/history";
      devshellCache = "${xdg.cacheHome}/nix-devshell";
      gamDir = "${xdg.configHome}/gam";
      gam = {
        dir = gamDir;
        serviceAccountFile = "${gamDir}/oauth2service.json";
      };

      # --- [SESSION_ENV] ----------------------------------------------------------------

      sessionEnv = {
        BAT_PAGER = "less -K";
        MANPAGER = "bat -plman";
        SQLITE_HISTORY = "${xdg.stateHome}/sqlite/history";
        DUCKDB_HISTORY = "${xdg.stateHome}/duckdb_history";
        NODE_REPL_HISTORY = "${xdg.stateHome}/node_repl_history";
      };

      # --- [DOTNET] ---------------------------------------------------------------------

      withDotnet = !host.isVps;
      dotnetSdk = pkgs.dotnetCorePackages.combinePackages [
        pkgs.dotnetCorePackages.sdk_11_0-bin
        pkgs.dotnetCorePackages.sdk_10_0-bin
      ];
      dotnetRoot = "${dotnetSdk}/share/dotnet";

      # --- [EDITOR] ---------------------------------------------------------------------

      editor =
        if host.isDarwin then pkgs.writeShellScriptBin "code-wait" ''exec code --wait "$@"'' else pkgs.nano;

      # --- [SHARED_ENV] -----------------------------------------------------------------

      sharedEnv =

        # --- [SFTP_REMOTES]

        sftpRemotes

        # --- [DOTNET]

        // lib.optionalAttrs withDotnet { DOTNET_ROOT = dotnetRoot; }
        // lib.optionalAttrs host.isDarwin {

          # --- [LOCALE_AND_EDITOR]

          # NixOS exports LANG (i18n) and EDITOR=nano (programs.nano) itself
          LANG = "en_US.UTF-8";
          EDITOR = editor.meta.mainProgram;
          VISUAL = editor.meta.mainProgram;

          # --- [CONFIG_PATHS]

          # On macOS each tool defaults to ~/Library/Application Support or /usr, never XDG
          FONTCONFIG_FILE = "${xdg.configHome}/fontconfig/fonts.conf";
          EZA_CONFIG_DIR = "${xdg.configHome}/eza";
          TLRC_CONFIG = "${xdg.configHome}/tlrc/config.toml";

          # --- [SERVICE_CLIENTS]

          ASC_TELEMETRY_DISABLED = "1";
          PDFM_MCP_TELEMETRY_DISABLED = "true";
          PYMOBILEDEVICE3_NATIVE = "1";
        }
        // {

          # --- [XDG]

          XDG_CONFIG_HOME = xdg.configHome;
          XDG_CACHE_HOME = xdg.cacheHome;
          XDG_DATA_HOME = xdg.dataHome;
          XDG_STATE_HOME = xdg.stateHome;
          XDG_BIN_HOME = xdg.binHome;

          # --- [PAGER]

          LESS = "-RFX";

          # --- [NH]

          NH_ELEVATION_STRATEGY = "passwordless";
          NH_NO_CHECKS = "1";

          # --- [SERVICE_CLIENTS]

          GOG_ACCOUNT = "personal";
          GOG_KEYRING_BACKEND = "file";
          GOG_AUTO_JSON = "1";
          GAMCFGDIR = gam.dir;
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
          TSCLI_OUTPUT = "json";
          __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS = host.fqdn;

          # --- [RCLONE]

          RCLONE_ASK_PASSWORD = "false";
          RCLONE_CACHE_DIR = "${xdg.cacheHome}/rclone";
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
          RCLONE_CONFIG_DRIVE_WORK_SERVICE_ACCOUNT_FILE = gam.serviceAccountFile;

          # --- [VERSION_CONTROL]

          GIT_CONFIG_NOSYSTEM = "1";
          GIT_LFS_SET_LOCKABLE_READONLY = "0";

          # --- [IMAGE]

          EXIFTOOL_HOME = "${xdg.configHome}/exiftool";
          CZKAWKA_CONFIG_PATH = "${xdg.configHome}/czkawka";
          CZKAWKA_CACHE_PATH = "${xdg.cacheHome}/czkawka";

          # --- [VIDEO]

          VLC_MISSING_FONTS = "error";
          AB_AV1_TEMP_DIR = "${xdg.cacheHome}/ab-av1";

          # --- [DOCUMENTS]

          TYPST_PACKAGE_PATH = "${xdg.dataHome}/typst/packages";
          TYPST_PACKAGE_CACHE_PATH = "${xdg.cacheHome}/typst/packages";
          PDFCPU_CONFIG_ROOT = xdg.configHome;

          # --- [GIS]

          PROJ_NETWORK = "ON";

          # --- [BLENDER]

          BLENDER_SYSTEM_SCRIPTS = "${xdg.dataHome}/blender/scripts";

          # --- [TOOLCHAINS]

          CARGO_INSTALL_ROOT = dirOf xdg.binHome;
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
        in
        {
          xdg = derived (lib.types.attrsOf lib.types.str) xdg;
          cargoHome = derived lib.types.str cargoHome;
          bashHistory = derived lib.types.str bashHistory;
          devshellCache = derived lib.types.str devshellCache;
          gam = derived (lib.types.attrsOf lib.types.str) gam;
          editor = derived lib.types.package editor;
          sessionEnv = derived (lib.types.attrsOf lib.types.str) sessionEnv;
          dotnetSdk = derived lib.types.package dotnetSdk;
          dotnetRoot = derived lib.types.str dotnetRoot;
          sharedEnv = derived (lib.types.attrsOf lib.types.str) sharedEnv;
          pathEntries = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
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
          variables = config.local.env.sharedEnv;
          etc."dotnet/install_location_${dotnetArch}" = lib.mkIf withDotnet { text = "${dotnetRoot}\n"; };
        };

      # --- [SHELL] ----------------------------------------------------------------------

      config.programs = {
        zsh = {
          enableCompletion = false;
          promptInit = "";
          shellInit = ''
            [[ -n ''${ZDOTDIR-} || ! -d ''${XDG_CONFIG_HOME:-$HOME/.config}/zsh ]] || export ZDOTDIR="''${XDG_CONFIG_HOME:-$HOME/.config}/zsh"
          '';
        };
        bash.interactiveShellInit = "HISTFILE=${bashHistory}";
      };
    };
}
