{
  launchdJob,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let
  mkInternal = type: default: mkDerived type default // { internal = true; };

  # --- [RESOLVERS] ----------------------------------------------------------------------

  expandTokens =
    home: user: value:
    lib.replaceStrings [ "$HOME" "$USER" ] [ home user ] (toString value);

  resolveOsEnv =
    osConfig: home: user:
    let
      osBase =
        osConfig.environment.variables |> lib.filterAttrs (_: v: v != null) |> lib.mapAttrs (_: lib.toList);
      osProfile =
        removeAttrs (osConfig.environment.profileRelativeEnvVars or { }) [ "PATH" ]
        |> lib.mapAttrs (
          _: suffixes: lib.concatMap (p: map (s: "${p}${s}") suffixes) osConfig.environment.profiles
        );
    in
    lib.zipAttrsWith (_: vals: lib.concatStringsSep ":" (lib.concatLists vals)) [
      osBase
      osProfile
    ]
    |> lib.mapAttrs (_: expandTokens home user);

  literalEnv =
    osConfig: homeVars: home: user:
    (resolveOsEnv osConfig home user)
    // (homeVars |> lib.filterAttrs (_: v: v != null) |> lib.mapAttrs (_: expandTokens home user))
    |> lib.filterAttrs (_: v: !lib.hasInfix "$" v);

  # HM systemd.nix emits unquoted KEY=VALUE; environment.d(5) unquotes whitespace, quotes, newlines, and escapes
  escapeEnvironmentD =
    v:
    if !lib.hasInfix "\n" v && builtins.match ".*[\t \"'\\\\$`].*" v == null then
      v
    else
      ''"${lib.replaceStrings [ "\\" "\"" "$" "`" "\n" ] [ "\\\\" "\\\"" "\\$" "\\`" "\\n" ] v}"'';
in
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      { config, lib, ... }:
      let
        inherit (config.local) host;
        isServer = lib.elem "server" host.roles;
        bashHistory = "${host.xdg.stateHome}/bash/history";
      in
      {

        # --- [ENVIRONMENT]

        environment.variables = {

          # --- [PAGER]

          LESS = "-RFX";

          # --- [VERSION_CONTROL]

          GIT_CONFIG_NOSYSTEM = "1";

          # --- [DIAGNOSTICS]

          RUST_BACKTRACE = "1";
          RUST_LIB_BACKTRACE = "0";

          # --- [SERVICE_CLIENTS]

          OP_FORMAT = "json";
          OP_ISO_TIMESTAMPS = "true";
          NO_UPDATE_NOTIFIER = "1";
        }
        // lib.optionalAttrs (!isServer) {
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
          OFFICECLI_SKIP_UPDATE = "1";
          OFFICECLI_NO_AUTO_INSTALL = "1";
          OFFICECLI_RESIDENT_FLUSH = "each";
          npm_config_update_notifier = "false";
          POWERSHELL_UPDATECHECK = "Off";
          CODERABBIT_CLI_DISABLE_AUTO_UPDATE = "true";
          RIVE_ANALYTICS = "0";
          TSCLI_OUTPUT = "json";
          __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS = host.fqdn;

          # --- [VIDEO]

          VLC_MISSING_FONTS = "error";

          # --- [GIS]

          PROJ_NETWORK = "ON";

          # --- [TOOLCHAINS]

          PULUMI_SKIP_UPDATE_CHECK = "true";
          VCPKG_DISABLE_METRICS = "1";
        };

        # --- [SHELL]

        # sudo keeps HOME, so the user's ZDOTDIR and history file stay out of root shells by EUID
        programs.zsh = {
          enableCompletion = false;
          promptInit = "";
          shellInit = ''
            (( ! EUID )) || [[ -n ''${ZDOTDIR-} || ! -d ''${XDG_CONFIG_HOME:-$HOME/.config}/zsh ]] || export ZDOTDIR="''${XDG_CONFIG_HOME:-$HOME/.config}/zsh"
          '';
        };
        programs.bash.interactiveShellInit = lib.optionalString host.homeManager ''
          if (( EUID )) && [[ $HOME == ${lib.escapeShellArg host.homeDir} ]]; then
            _session_env=${lib.escapeShellArg "${host.profileDir}/etc/profile.d/session-env.sh"}
            [[ ! -r $_session_env ]] || . "$_session_env"
            HISTFILE=${lib.escapeShellArg bashHistory}
            unset _session_env
          fi
        '';
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) host;

        # --- [PATH_ENTRIES]

        # Keep managed packages ahead of user-installed commands.
        pathEntries = lib.optional (host.profileDir != null) "${host.profileDir}/bin" ++ [
          host.xdg.binHome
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

        # --- [ENVIRONMENT]

        environment = {
          profiles = lib.mkForce [
            "/etc/profiles/per-user/$USER"
            "/run/current-system/sw"
          ];
          shells = [ host.shell ];
          systemPath = lib.mkForce pathEntries;
          etc.paths = {
            text = lib.concatLines pathEntries;
            knownSha256Hashes = [ "b69252d9ef27a2902707ee4a1217110cd2ab49d013a0a52cc9c39b81dd0298b5" ];
          };
          variables = {

            # --- [LOCALE]

            # NixOS exports LANG from i18n.defaultLocale
            LANG = "en_US.UTF-8";

            # --- [SERVICE_CLIENTS]

            ASC_TELEMETRY_DISABLED = "1";
            PDFM_MCP_TELEMETRY_DISABLED = "true";
            PYMOBILEDEVICE3_NATIVE = "1";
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
          inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
          inherit (config.local) host;
          inherit (config) xdg;

          # --- [PATHS]

          cacheBase = xdg.cacheHome;
          nixProfiles =
            osConfig.environment.profiles
            |> lib.reverseList
            |> map (expandTokens config.home.homeDirectory config.home.username)
            |> lib.concatStringsSep " ";

          # --- [SESSION_ENV]

          resolved =
            literalEnv osConfig config.home.sessionVariables config.home.homeDirectory
              config.home.username;
          prependPath = lib.unique config.local.shell.prependPath;
          pathEntries = lib.optionals isDarwin (
            lib.subtractLists prependPath (lib.unique (lib.splitString ":" osConfig.environment.systemPath))
          );
          sessionNames = builtins.attrNames resolved;
          systemPath = lib.concatStringsSep ":" pathEntries;
          envStamp =
            {
              inherit
                resolved
                pathEntries
                prependPath
                ;
            }
            |> builtins.toJSON
            |> builtins.hashString "sha256"
            |> builtins.substring 0 16;
          zshBin = lib.getExe (if config.programs.zsh.enable then config.programs.zsh.package else pkgs.zsh);
          sessionEnvZshText = ''
            if [[ ''${SESSION_ENV_STAMP-} != ${envStamp} ]]; then
              () {
                local -a _keep=(${lib.escapeShellArgs sessionNames})
                local -a _stale=(''${''${=SESSION_ENV_NAMES-}:|_keep})
                (( ! $#_stale )) || unset -- $_stale
              }
              export ${
                lib.concatMapAttrsStringSep " " (k: v: "${k}=${lib.escapeShellArg v}") resolved
              } SESSION_ENV_STAMP=${envStamp} SESSION_ENV_NAMES=${lib.escapeShellArg (toString sessionNames)}
            fi
            ${lib.optionalString (pathEntries != [ ]) ''
              if [[ ''${IN_NIX_SHELL-} != pure ]] &&
                [[ ''${SESSION_PATH_MANAGED-} != ${lib.escapeShellArg systemPath} || ":$PATH:" != *:${lib.escapeShellArg systemPath}:* ]]; then
                () {
                  local -a _desired=(${lib.escapeShellArgs pathEntries})
                  local -a _managed=(''${(s.:.)SESSION_PATH_MANAGED} $_desired)
                  local _i=''${path[(i)(''${(j:|:)~''${(@b)_managed}})]}
                  path=("''${(@)path[1,_i-1]}" "''${_desired[@]}" "''${(@)''${(@)path[_i,-1]}:|_managed}")
                }
                export SESSION_PATH_MANAGED=${lib.escapeShellArg systemPath}
              fi
            ''}
            ${lib.optionalString (prependPath != [ ]) ''
              path=(${lib.escapeShellArgs prependPath} "''${path[@]}")
            ''}
          '';
          # POSIX sh artifact sourced by the system Bash setup and the agent hook.
          sessionEnvShText = ''
            # shellcheck shell=sh
            if [ "''${SESSION_ENV_STAMP:-}" != ${lib.escapeShellArg envStamp} ]; then
              for _k in ''${SESSION_ENV_NAMES:-}; do
                case $_k in
                  ${lib.concatStringsSep "|" sessionNames}) ;;
                  *) unset "$_k" ;;
                esac
              done
              unset _k
              export ${
                lib.concatMapAttrsStringSep " " (k: v: "${k}=${lib.escapeShellArg v}") resolved
              } SESSION_ENV_STAMP=${lib.escapeShellArg envStamp} SESSION_ENV_NAMES=${lib.escapeShellArg (toString sessionNames)}
            fi
            ${lib.optionalString (prependPath != [ ] || pathEntries != [ ]) ''
              _session_path=${lib.escapeShellArg (lib.concatMapStrings (p: "${p}:") prependPath)}
              _session_rest=''${PATH+"$PATH:"}
              ${lib.optionalString (pathEntries != [ ]) ''
                _session_wanted=""
                _session_managed=""
                if [ "''${IN_NIX_SHELL-}" != pure ]; then
                  _session_wanted=${lib.escapeShellArg "${systemPath}:"}
                  _session_managed=":''${SESSION_PATH_MANAGED:+$SESSION_PATH_MANAGED:}$_session_wanted"
                  export SESSION_PATH_MANAGED=${lib.escapeShellArg systemPath}
                fi
              ''}
              while [ -n "$_session_rest" ]; do
                _session_entry=''${_session_rest%%:*}
                _session_rest=''${_session_rest#*:}
                ${lib.optionalString (prependPath != [ ]) ''
                  case $_session_entry in
                    ${lib.concatMapStringsSep "|" lib.escapeShellArg prependPath}) continue ;;
                  esac
                ''}
                ${lib.optionalString (pathEntries != [ ]) ''
                  case ''${_session_managed-} in
                    *":$_session_entry:"*)
                      _session_path=$_session_path$_session_wanted
                      _session_wanted=
                      continue
                      ;;
                  esac
                ''}
                _session_path=$_session_path$_session_entry:
              done
              _session_path=$_session_path''${_session_wanted-}
              export PATH="''${_session_path%:}"
              unset _session_path _session_rest _session_entry _session_wanted _session_managed
            ''}
          '';
          sessionEnvPkg = pkgs.runCommandLocal "session-env" { } ''
            mkdir -p "$out/etc/profile.d"
            cp ${pkgs.writeText "session-env.zsh" sessionEnvZshText} "$out/etc/profile.d/session-env.zsh"
            ${zshBin} -f -c 'zcompile -- "$1"' _ "$out/etc/profile.d/session-env.zsh"
            cp ${pkgs.writeText "session-env.sh" sessionEnvShText} "$out/etc/profile.d/session-env.sh"
          '';
        in
        {
          imports = [ siteOptions ];

          # --- [OPTIONS]

          options.local = {
            cacheBase = mkInternal lib.types.str cacheBase;
            directories = lib.mkOption {
              type = lib.types.attrsOf (lib.types.listOf lib.types.str);
              default = { };
            };
            resolvedEnv = mkInternal (lib.types.attrsOf lib.types.str) resolved;
            shell = {
              nixProfiles = mkInternal lib.types.str nixProfiles;
              pathEntries = mkInternal (lib.types.listOf lib.types.str) pathEntries;
              # Sole cross-shell PATH-prepend registry (supersedes deleted options.local.envs.priorityPath)
              prependPath = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
              };
              sessionEnvZsh = mkInternal lib.types.str sessionEnvZshText;
              sessionEnvSh = mkInternal lib.types.str sessionEnvShText;
              sessionEnvPkg = mkInternal lib.types.package sessionEnvPkg;
              sessionEnvStamp = mkInternal lib.types.str envStamp;
            };
          };

          # --- [DEFINITIONS]

          config.local.directories."755" = [
            "${cacheBase}/dylint/drivers"
            "${xdg.stateHome}/bash"
            "${xdg.stateHome}/less"
            "${xdg.stateHome}/psql"
            "${xdg.stateHome}/python"
          ];

          # --- [PACKAGES]

          config.home.packages = [ sessionEnvPkg ];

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

          # --- [SESSION_VARIABLES]

          config.home.sessionVariables = {

            # --- [SHELL_AND_CLI]

            LESSHISTFILE = "${xdg.stateHome}/less/history";
            INPUTRC = "${xdg.configHome}/readline/inputrc";
            PSQL_HISTORY = "${xdg.stateHome}/psql/history";
            PGPASSFILE = "${xdg.configHome}/pg/pgpass";
            PGSERVICEFILE = "${xdg.configHome}/pg/pg_service.conf";
            GNUPGHOME = "${xdg.dataHome}/gnupg";

            # --- [SERVICE_CLIENTS]

            CR_CLI_LOG_FILE = "${xdg.stateHome}/coderabbit/cli.log";
            REGCTL_CONFIG = "${xdg.configHome}/regctl/config.json";
            NOTEBOOKLM_HOME = "${xdg.dataHome}/notebooklm";
            COPILOT_HOME = "${xdg.dataHome}/copilot";
            # Non-secret service endpoints (zero 1Password lookup)
            NX_SELF_HOSTED_REMOTE_CACHE_SERVER = config.local.site.network.services.nx-cache.url;
            R2_ENDPOINT = "https://${config.local.site.network.cloudflare.r2Endpoint}";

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
            DYLINT_DRIVER_PATH = "${cacheBase}/dylint/drivers";
            MPLCONFIGDIR = "${xdg.cacheHome}/matplotlib";
            DRJIT_CACHE_DIR = "${xdg.cacheHome}/drjit";
            GEM_SPEC_CACHE = "${xdg.cacheHome}/gem/specs";
            PULUMI_HOME = "${xdg.dataHome}/pulumi";
            MCP_REMOTE_CONFIG_DIR = "${xdg.stateHome}/mcp-auth";
            PKL_CACHE_DIR = "${xdg.cacheHome}/pkl";
          };
          config.systemd.user.sessionVariables = lib.mkIf isLinux (
            lib.mapAttrs (_: v: lib.mkDefault (escapeEnvironmentD v)) resolved
          );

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

      # --- [DARWIN]

      darwin =
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          inherit (config.local) host secrets resolvedEnv;
          inherit (config.local.shell) nixProfiles pathEntries prependPath;

          # --- [GUI_ENV]

          rows = resolvedEnv // {
            PATH = lib.concatStringsSep ":" (lib.unique (prependPath ++ pathEntries));
            SESSION_PATH_MANAGED = lib.concatStringsSep ":" pathEntries;
            SSH_AUTH_SOCK = secrets.sshAgentSocket;
            NIX_PROFILES = nixProfiles;
          };
          allRowNames = lib.attrNames rows ++ secrets.cacheNames;
          rowNames = pkgs.writeText "gui-env-names" (lib.concatLines allRowNames);
          guiEnv = pkgs.writeShellApplication {
            name = "gui-env";
            excludeShellChecks = [ "SC1091" ];
            text = ''
              shopt -s array_expand_once
              ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
              pairs=(${
                rows
                |> lib.concatMapAttrsStringSep " " (
                  name: value: "${lib.escapeShellArg name} ${lib.escapeShellArg value}"
                )
              })
              declare -A keep=(${lib.concatMapStringsSep " " (k: "[${lib.escapeShellArg k}]=1") allRowNames})
              cleared=()
              unset ${lib.escapeShellArgs secrets.cacheNames}
              [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || . ${lib.escapeShellArg secrets.sessionCache}
              for k in ${lib.escapeShellArgs secrets.cacheNames}; do
                if [[ -n ''${!k-} ]]; then pairs+=("$k" "''${!k}"); else cleared+=("$k"); fi
              done
              if [[ -f $ledger ]]; then
                while IFS= read -r k; do
                  [[ -z $k || -v keep[$k] ]] || cleared+=("$k")
                done <"$ledger"
              fi
              /bin/launchctl setenv "''${pairs[@]}"
              (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
              [[ -d ''${ledger%/*} ]] || /bin/mkdir -p "''${ledger%/*}"
              /bin/cp -f ${rowNames} "$ledger"
            '';
          };
        in
        {

          # --- [LAUNCHD]

          # gui-env exports the GUI session via launchctl setenv without bulk per-agent EnvironmentVariables
          config.launchd.agents.gui-env = {
            enable = true;
            config = launchdJob {
              name = "gui-env";
              argv = [ (lib.getExe guiEnv) ];
              logDir = "${host.logDir}/launchd";
              extra = {
                RunAtLoad = true;
                WatchPaths = [ secrets.sessionCache ];
                ThrottleInterval = 1;
              };
            };
          };
        };
    };
  };
}
