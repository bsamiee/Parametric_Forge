{
  lib,
  mkDerived,
  ...
}:
let
  mkInternal = type: default: mkDerived type default // { internal = true; };

  # --- [HELPERS] ------------------------------------------------------------------------

  renderValue = v: if builtins.isBool v then lib.boolToString v else toString v;
  escapeEnvironmentD = v: ''"${lib.replaceStrings [ "\\" "\"" "$" ] [ "\\\\" "\\\"" "$$" ] v}"'';
in
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base.environment.variables = {
      GIT_CONFIG_NOSYSTEM = "1";
      LESS = "-RFX";
    };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.home-manager.users.${config.local.user.username}.local.shell) userPath;
      in
      {

        # --- [ENVIRONMENT]

        environment = {
          profiles = lib.mkForce [
            "/etc/profiles/per-user/$USER"
            "/run/current-system/sw"
          ];
          systemPath = lib.mkForce [
            "/run/current-system/sw/bin"
            "${config.homebrew.prefix}/bin"
            "/usr/local/bin"
            "/System/Cryptexes/App/usr/bin"
            "/usr/bin"
            "/bin"
            "/usr/sbin"
            "/sbin"
          ];
          etc.paths = {
            text = lib.concatLines (lib.splitString ":" config.environment.systemPath);
            knownSha256Hashes = [ "b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5" ];
          };
        };

        # --- [ZSH]

        programs.zsh.enableBashCompletion = false;

        # --- [USER_SESSION]

        system.activationScripts.postActivation.text = lib.mkIf config.local.host.homeManager ''
          /bin/launchctl config user path ${lib.escapeShellArg userPath} >/dev/null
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

      environment.pathsToLink = [ "/share/zsh" ];
      environment.localBinInPath = true;

      # --- [LOCALE]

      time.timeZone = "America/Chicago";
    };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager = {

      # --- [BASE]

      base =
        {
          config,
          lib,
          osConfig,
          pkgs,
          ...
        }:
        let
          inherit (pkgs.stdenv.hostPlatform) isLinux;
          inherit (config.local) host;
          inherit (config) xdg;
          sessionVars =
            config.home.sessionVariables |> lib.filterAttrs (_: v: v != null) |> lib.mapAttrs (_: renderValue);
          sessionVarNames = builtins.attrNames sessionVars;
          literalSession = lib.filterAttrs (_: v: v != "" && !lib.hasInfix "$" v) sessionVars;
          hmVarsStore = "${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh";
          linuxUserPath = lib.unique (
            [ xdg.binHome ] ++ lib.filter (p: !lib.hasInfix "$" p) config.home.sessionPath
          );
          dedupBashPath = raw: ''
            _fp_out=:
            IFS=: read -ra _fp_parts <<<"${raw}"
            for _fp_dir in "''${_fp_parts[@]}"; do
              [[ -z $_fp_dir || $_fp_out == *":$_fp_dir:"* ]] || _fp_out+="$_fp_dir:"
            done
            _fp_out=''${_fp_out#:}
            PATH=''${_fp_out%:}
            unset _fp_out _fp_parts _fp_dir'';
        in
        {

          # --- [OPTIONS]

          options.local = {
            directories = lib.mkOption {
              type = lib.types.attrsOf (lib.types.listOf lib.types.str);
              default = { };
            };
            shell = {
              nonInteractiveEnvVars = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [
                  "CI"
                  "CLAUDECODE"
                  "CODEX_CI"
                  "CODEX_SANDBOX"
                  "AGENT"
                  "ANTIGRAVITY_AGENT"
                ];
                description = "Environment variables indicating a non-interactive or agent-driven shell.";
              };
              literalSession = mkInternal (lib.types.attrsOf lib.types.str) literalSession;
              userPath = mkInternal lib.types.str (
                lib.concatStringsSep ":" (
                  lib.unique (
                    config.home.sessionPath
                    ++ lib.optionals (osConfig.environment ? systemPath) (
                      lib.splitString ":" osConfig.environment.systemPath
                    )
                  )
                )
              );
            };
          };

          # --- [MODULE_ARGUMENTS]

          config._module.args = { inherit dedupBashPath; };

          # --- [DEFINITIONS]

          config.local.directories."755" = [ "${xdg.stateHome}/less" ];

          # --- [XDG]

          config.xdg = {
            enable = true;
            userDirs = lib.mkIf isLinux {
              enable = true;
              createDirectories = true;
              desktop = null;
              music = null;
              pictures = null;
              publicShare = null;
              templates = null;
              videos = null;
              projects = host.devRoot;
            };
            autostart = lib.mkIf isLinux {
              enable = true;
              readOnly = true;
            };
          };
          config.home.preferXdgDirectories = true;
          config.programs.gpg = {
            enable = true;
            package = null;
            homedir = "${xdg.dataHome}/gnupg";
          };

          # --- [BASH]

          config.programs.bash = {
            enable = true;
            enableCompletion = false;
            package = null;
            historyFile = "${xdg.stateHome}/bash/history";
            profileExtra = ''
              [[ -z ''${_hm_sess_vars_ran-} ]] || {
                export __HM_SESS_VARS_SOURCED=${lib.escapeShellArg hmVarsStore}
                unset _hm_sess_vars_ran
              }
            '';
            initExtra = lib.mkOrder 100 ''
              [[ -n ''${IN_NIX_SHELL-} || ''${__HM_SESS_VARS_SOURCED-} == ${lib.escapeShellArg hmVarsStore} ]] || {
                unset __HM_SESS_VARS_SOURCED
                source ${lib.escapeShellArg hmVarsStore} && {
                  export __HM_SESS_VARS_SOURCED=${lib.escapeShellArg hmVarsStore}
                  unset _hm_sess_vars_ran
                  ${dedupBashPath "$PATH"}
                }
              }
            '';
          };

          # --- [SESSION_VARIABLES]

          config.home.sessionVariables = {
            inherit (osConfig.environment.variables)
              GIT_CONFIG_NOSYSTEM
              LESS
              NH_ELEVATION_STRATEGY
              NH_FLAKE
              NH_NO_CHECKS
              NH_NO_VALIDATE
              NIX_PATH
              NIX_SSHOPTS
              ;

            # --- [SHELL_AND_CLI]

            LESSHISTFILE = "${xdg.stateHome}/less/history";
            INPUTRC = "${xdg.configHome}/readline/inputrc";

            # --- [DIAGNOSTICS]

            RUST_BACKTRACE = "1";
            RUST_LIB_BACKTRACE = "0";

            # --- [SERVICE_CLIENTS]

            AWS_CLI_AGENT_TOOLKIT_HINT_DISABLED = "true";
            AWS_CLI_SESSION_ID_DISABLED = "true";
            AWS_PAGER = "";
            AWS_REGION = "us-east-1";
            CLOUDFLARE_ACCOUNT_ID = config.local.site.network.cloudflare.accountId;
            CLOUDSDK_CORE_DISABLE_PROMPTS = "1";
            CLOUDSDK_CORE_DISABLE_USAGE_REPORTING = "true";
            CODERABBIT_CLI_DISABLE_AUTO_UPDATE = "true";
            COPILOT_HOME = "${xdg.dataHome}/copilot";
            CR_CLI_LOG_FILE = "${xdg.stateHome}/coderabbit/cli.log";
            DOCTL_DISABLE_DEVICE_ID = "1";
            DOCTL_NO_UPDATE_CHECK = "1";
            DOPPLER_ENABLE_VERSION_CHECK = "false";
            GH_NO_EXTENSION_UPDATE_NOTIFIER = "1";
            GH_NO_UPDATE_NOTIFIER = "1";
            GOG_ACCOUNT = "personal";
            GOG_AUTO_JSON = "1";
            GOG_KEYRING_BACKEND = "file";
            HIGGSFIELD_DISABLE_TELEMETRY = "1";
            HIGGSFIELD_NO_UPDATE_CHECK = "1";
            HOSTINGER_FORMAT = "json";
            HOSTINGER_NO_INPUT = "true";
            NOTEBOOKLM_HOME = "${xdg.dataHome}/notebooklm";
            NO_UPDATE_NOTIFIER = "1";
            NX_SELF_HOSTED_REMOTE_CACHE_SERVER = config.local.site.network.services.nx-cache.url;
            OFFICECLI_NO_AUTO_INSTALL = "1";
            OFFICECLI_RESIDENT_FLUSH = "each";
            OFFICECLI_SKIP_UPDATE = "1";
            OP_FORMAT = "json";
            OP_ISO_TIMESTAMPS = "true";
            R2_ENDPOINT = config.local.site.network.cloudflare.r2Endpoint;
            REGCTL_CONFIG = "${xdg.configHome}/regctl/config.json";
            RIVE_ANALYTICS = "0";
            TSCLI_OUTPUT = "json";
            __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS = host.fqdn;

            # --- [IMAGE]

            CZKAWKA_CONFIG_PATH = "${xdg.configHome}/czkawka";
            CZKAWKA_CACHE_PATH = "${xdg.cacheHome}/czkawka";

            # --- [VIDEO]

            AB_AV1_TEMP_DIR = "${xdg.cacheHome}/ab-av1";
            VLC_MISSING_FONTS = "error";

            # --- [GIS]

            PROJ_NETWORK = "ON";

            # --- [DOCUMENTS]

            TYPST_PACKAGE_PATH = "${xdg.dataHome}/typst/packages";
            TYPST_PACKAGE_CACHE_PATH = "${xdg.cacheHome}/typst/packages";
            PDFCPU_CONFIG_ROOT = xdg.configHome;

            # --- [TOOLCHAINS]

            DYLINT_HOME = "${xdg.cacheHome}/dylint";
            MPLCONFIGDIR = "${xdg.cacheHome}/matplotlib";
            GEM_SPEC_CACHE = "${xdg.cacheHome}/gem/specs";
            PULUMI_DISABLE_HINTS = "true";
            PULUMI_HIDE_NOTIFICATIONS = "true";
            PULUMI_HOME = "${xdg.dataHome}/pulumi";
            PULUMI_SKIP_UPDATE_CHECK = "true";
            MCP_REMOTE_CONFIG_DIR = "${xdg.stateHome}/mcp-auth";
            VCPKG_DISABLE_METRICS = "1";
          };
          config.home.sessionVariablesExtra = ''
            _hm_prev=''${__HM_SESS_VARS_NAMES-}
            while [ -n "$_hm_prev" ]; do
              _hm_k=''${_hm_prev%% *}
              case $_hm_prev in
                *" "*) _hm_prev=''${_hm_prev#* } ;;
                *) _hm_prev="" ;;
              esac
              case $_hm_k in
                ${lib.concatStringsSep "|" sessionVarNames}) ;;
                *) unset "$_hm_k" ;;
              esac
            done
            unset _hm_prev _hm_k
            export __HM_SESS_VARS_NAMES=${lib.escapeShellArg (toString sessionVarNames)}
            _hm_sess_vars_ran=1
          '';
          config.systemd.user.sessionVariables = lib.mkIf isLinux (
            lib.mapAttrs (_: v: lib.mkDefault (escapeEnvironmentD v)) literalSession
          );
          config.xdg.configFile."environment.d/60-user-path.conf" = lib.mkIf isLinux {
            text = ''PATH="${lib.concatStringsSep ":" linuxUserPath}:$PATH"'';
          };

          # --- [DIRECTORIES]

          config.home.activation.directories =
            lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ]
              (
                config.local.directories
                |> lib.filterAttrs (_: dirs: dirs != [ ])
                |> lib.concatMapAttrsStringSep "\n" (
                  mode: dirs: "run mkdir -p -m ${mode} -- ${lib.escapeShellArgs (lib.unique dirs)}"
                )
              );
        };

      # --- [DARWIN]

      darwin =
        {
          config,
          lib,
          osConfig,
          ...
        }:
        let
          expandUser = lib.replaceStrings [ "$USER" ] [ config.home.username ];
        in
        {
          disabledModules = [ "targets/darwin/terminfo.nix" ];

          # --- [SESSION_VARIABLES]

          home.language.base = "en_US.UTF-8";
          home.sessionPath = lib.mkBefore [
            config.xdg.binHome
            "${config.home.profileDirectory}/bin"
          ];
          home.sessionVariables =
            lib.mapAttrs (_: v: lib.mkDefault (expandUser (toString v))) osConfig.environment.variables
            // {
              ASC_TELEMETRY_DISABLED = "1";
              PDFM_MCP_TELEMETRY_DISABLED = "true";
              PYMOBILEDEVICE3_NATIVE = "1";
            };
        };
    };
  };
}
