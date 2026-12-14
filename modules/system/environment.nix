{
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
      # Both host modules normalize environment.variables before exposing it
      osBase = lib.mapAttrs (_: lib.singleton) osConfig.environment.variables;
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

  # environment.d preserves newlines inside a quoted value and expands dollars after parsing
  escapeEnvironmentD = v: ''"${lib.replaceStrings [ "\\" "\"" "$" ] [ "\\\\" "\\\"" "$$" ] v}"'';

  pathState = prependPath: pathEntries: {
    SESSION_PATH_MANAGED = lib.concatStringsSep ":" pathEntries;
    SESSION_PATH_PRIORITY = lib.concatStringsSep ":" prependPath;
  };
in
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      { config, lib, ... }:
      let
        inherit (config.local) host user;
        isServer = lib.elem "server" host.roles;
        home = config.home-manager.users.${user.username};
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
          CODERABBIT_CLI_DISABLE_AUTO_UPDATE = "true";
          RIVE_ANALYTICS = "0";
          TSCLI_OUTPUT = "json";
          __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS = host.fqdn;

          # --- [VIDEO]

          VLC_MISSING_FONTS = "error";

          # --- [GIS]

          PROJ_NETWORK = "ON";

          # --- [TOOLCHAINS]

          PULUMI_DISABLE_HINTS = "true";
          PULUMI_HIDE_NOTIFICATIONS = "true";
          PULUMI_SKIP_UPDATE_CHECK = "true";
          VCPKG_DISABLE_METRICS = "1";
        };

        # --- [SHELL]

        programs.bash.interactiveShellInit = lib.optionalString host.homeManager ''
          if (( EUID )) && [[ $HOME == ${lib.escapeShellArg host.homeDir} ]]; then
            _session_env=${lib.escapeShellArg "${home.home.profileDirectory}/etc/profile.d/session-env.sh"}
            [[ ! -r $_session_env ]] || . "$_session_env"
            HISTFILE=''${XDG_STATE_HOME:-${lib.escapeShellArg home.xdg.stateHome}}/bash/history
            unset _session_env
          fi
        '';
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let

        # --- [PATH_ENTRIES]

        # /etc/paths and launchctl's user-domain default apply to every local account
        pathEntries = [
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
          systemPath = lib.mkForce pathEntries;
          etc.paths = {
            text = lib.concatLines (lib.splitString ":" config.environment.systemPath);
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

          nixProfiles =
            osConfig.environment.profiles
            |> lib.reverseList
            |> map (expandTokens config.home.homeDirectory config.home.username)
            |> lib.concatStringsSep " ";

          # --- [SESSION_ENV]

          resolved =
            literalEnv osConfig config.home.sessionVariables config.home.homeDirectory
              config.home.username;
          inherit (config.local.shell) prependPath;
          pathEntries = lib.optionals isDarwin (
            [
              xdg.binHome
              "${config.home.profileDirectory}/bin"
            ]
            ++ lib.splitString ":" osConfig.environment.systemPath
            |> lib.unique
            |> lib.subtractLists prependPath
          );
          sessionNames = builtins.attrNames resolved;
          paths = pathState prependPath pathEntries;
          basePath = lib.escapeShellArg paths.SESSION_PATH_MANAGED;
          priorityPath = lib.escapeShellArg paths.SESSION_PATH_PRIORITY;
          baselinePath = lib.escapeShellArg (lib.concatStringsSep ":" (prependPath ++ pathEntries));
          envStamp =
            {
              inherit resolved paths;
            }
            |> builtins.toJSON
            |> builtins.hashString "sha256"
            |> builtins.substring 0 16;
          exportSession = ''
            export ${lib.concatMapAttrsStringSep " " (k: v: "${k}=${lib.escapeShellArg v}") resolved} \
              SESSION_ENV_STAMP=${envStamp} SESSION_ENV_NAMES=${lib.escapeShellArg (toString sessionNames)}
          '';
          sessionEnvZshText = ''
            if [[ ''${SESSION_ENV_STAMP-} != ${envStamp} ]]; then
              _session_prev=''${SESSION_ENV_NAMES-}
              ${exportSession}
              () {
                local -a _keep=(''${=SESSION_ENV_NAMES})
                local -a _stale=(''${''${=_session_prev}:|_keep})
                (( ! $#_stale )) || unset -- $_stale
              }
              unset _session_prev
            fi
            if [[ ''${SESSION_PATH_PRIORITY-} != ${priorityPath} || ( -n ${priorityPath} && "''${PATH-}:" != ${priorityPath}:* ) ]] || {
              [[ ''${IN_NIX_SHELL-} != pure ]] &&
                [[ ''${SESSION_PATH_MANAGED-} != ${basePath} || ( -n ${basePath} && ":''${PATH-}:" != *:${basePath}:* ) ]]
            }; then
              () {
                local -a _priority=(${lib.escapeShellArgs prependPath})
                local -a _owned_priority=(''${(s.:.)''${SESSION_PATH_PRIORITY-}} "''${_priority[@]}")
                local -a _path=("''${(@)path:|_owned_priority}")
                if [[ ''${IN_NIX_SHELL-} != pure ]] &&
                  [[ ''${SESSION_PATH_MANAGED-} != ${basePath} || ( -n ${basePath} && ":''${(j.:.)_path}:" != *:${basePath}:* ) ]]; then
                  local -a _desired=(${lib.escapeShellArgs pathEntries})
                  local -a _managed=(''${(s.:.)''${SESSION_PATH_MANAGED-}} "''${_desired[@]}")
                  local _i=''${_path[(i)(''${(j:|:)~''${(@b)_managed}})]}
                  _path=("''${(@)_path[1,_i-1]}" "''${_desired[@]}" "''${(@)''${(@)_path[_i,-1]}:|_managed}")
                  export SESSION_PATH_MANAGED=${basePath}
                fi
                path=("''${_priority[@]}" "''${_path[@]}")
                export SESSION_PATH_PRIORITY=${priorityPath}
              }
            fi
          '';
          # POSIX sh artifact sourced by the system Bash setup and the agent hook; a current stamp and PATH order return before the rebuild parses
          sessionEnvShText = ''
            # shellcheck shell=sh
            case "''${SESSION_ENV_STAMP-}::''${IN_NIX_SHELL-}::''${SESSION_PATH_PRIORITY-}::''${SESSION_PATH_MANAGED-}::''${PATH-}:" in
              ${
                lib.concatMapStringsSep " | "
                  (
                    rest:
                    lib.escapeShellArg "${envStamp}::::${paths.SESSION_PATH_PRIORITY}::${paths.SESSION_PATH_MANAGED}::${paths.SESSION_PATH_PRIORITY}${
                      lib.optionalString (prependPath != [ ]) ":"
                    }"
                    + rest
                  )
                  {
                    true = [ "*" ];
                    false = [
                      "${lib.escapeShellArg "${paths.SESSION_PATH_MANAGED}:"}*"
                      "*${lib.escapeShellArg ":${paths.SESSION_PATH_MANAGED}:"}*"
                    ];
                  }
                  .${lib.boolToString (pathEntries == [ ])}
              }) return 0 ;;
            esac
            if [ "''${SESSION_ENV_STAMP:-}" != ${lib.escapeShellArg envStamp} ]; then
              for _k in ''${SESSION_ENV_NAMES:-}; do
                case $_k in
                  ${lib.concatStringsSep "|" sessionNames}) ;;
                  *) unset "$_k" ;;
                esac
              done
              unset _k
              ${exportSession}
            fi
            if [ "''${PATH-}" != ${baselinePath} ] ||
               [ "''${SESSION_PATH_PRIORITY-}" != ${priorityPath} ] ||
               [ "''${SESSION_PATH_MANAGED-}" != ${basePath} ]; then
              _session_path=${lib.escapeShellArg (lib.concatMapStrings (p: "${p}:") prependPath)}
              _session_priority=":''${SESSION_PATH_PRIORITY:+$SESSION_PATH_PRIORITY:}$_session_path"
              _session_rest=''${PATH+"$PATH:"}
              _session_wanted=""
              _session_managed=""
              if [ "''${IN_NIX_SHELL-}" != pure ]; then
                _session_wanted=${lib.escapeShellArg (lib.concatMapStrings (p: "${p}:") pathEntries)}
                _session_managed=":''${SESSION_PATH_MANAGED:+$SESSION_PATH_MANAGED:}$_session_wanted"
                export SESSION_PATH_MANAGED=${basePath}
              fi
              while [ -n "$_session_rest" ]; do
                _session_entry=''${_session_rest%%:*}
                _session_rest=''${_session_rest#*:}
                case $_session_priority in *":$_session_entry:"*) continue ;; esac
                case $_session_managed in
                  *":$_session_entry:"*)
                    _session_path=$_session_path$_session_wanted
                    _session_wanted=
                    continue
                    ;;
                esac
                _session_path=$_session_path$_session_entry:
              done
              _session_path=$_session_path$_session_wanted
              export PATH="''${_session_path%:}" SESSION_PATH_PRIORITY=${priorityPath}
              unset _session_path _session_priority _session_rest _session_entry _session_wanted _session_managed
            fi
          '';
          sessionEnvPkg =
            pkgs.runCommandLocal "session-env"
              {
                inherit sessionEnvZshText sessionEnvShText;
                passAsFile = [
                  "sessionEnvZshText"
                  "sessionEnvShText"
                ];
              }
              ''
                mkdir -p "$out/etc/profile.d"
                cp "$sessionEnvZshTextPath" "$out/etc/profile.d/session-env.zsh"
                ${lib.getExe config.programs.zsh.package} -f -c 'zcompile -- "$1"' _ "$out/etc/profile.d/session-env.zsh"
                cp "$sessionEnvShTextPath" "$out/etc/profile.d/session-env.sh"
              '';
        in
        {
          imports = [ siteOptions ];

          # --- [OPTIONS]

          options.local = {
            directories = lib.mkOption {
              type = lib.types.attrsOf (lib.types.listOf lib.types.str);
              default = { };
            };
            resolvedEnv = mkInternal (lib.types.attrsOf lib.types.str) resolved;
            shell = {
              nixProfiles = mkInternal lib.types.str nixProfiles;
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
              pathEntries = mkInternal (lib.types.listOf lib.types.str) pathEntries;
              prependPath = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                apply = lib.unique;
              };
              sessionEnvZsh = mkInternal lib.types.str sessionEnvZshText;
              sessionEnvPkg = mkInternal lib.types.package sessionEnvPkg;
              sessionEnvStamp = mkInternal lib.types.str envStamp;
            };
          };

          # --- [DEFINITIONS]

          config.local.directories."755" = [
            "${xdg.stateHome}/bash"
            "${xdg.stateHome}/less"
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
          config.programs.gpg = {
            enable = true;
            package = null;
            homedir = "${xdg.dataHome}/gnupg";
          };

          # --- [SESSION_VARIABLES]

          config.home.sessionVariables = {

            # --- [SHELL_AND_CLI]

            LESSHISTFILE = "${xdg.stateHome}/less/history";
            INPUTRC = "${xdg.configHome}/readline/inputrc";

            # --- [SERVICE_CLIENTS]

            CR_CLI_LOG_FILE = "${xdg.stateHome}/coderabbit/cli.log";
            REGCTL_CONFIG = "${xdg.configHome}/regctl/config.json";
            NOTEBOOKLM_HOME = "${xdg.dataHome}/notebooklm";
            COPILOT_HOME = "${xdg.dataHome}/copilot";
            # Non-secret site facts, read without a 1Password lookup
            NX_SELF_HOSTED_REMOTE_CACHE_SERVER = config.local.site.network.services.nx-cache.url;
            CLOUDFLARE_ACCOUNT_ID = config.local.site.network.cloudflare.accountId;
            R2_ENDPOINT = config.local.site.network.cloudflare.r2Endpoint;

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

            DYLINT_HOME = "${xdg.cacheHome}/dylint";
            MPLCONFIGDIR = "${xdg.cacheHome}/matplotlib";
            DRJIT_CACHE_DIR = "${xdg.cacheHome}/drjit";
            GEM_SPEC_CACHE = "${xdg.cacheHome}/gem/specs";
            PULUMI_HOME = "${xdg.dataHome}/pulumi";
            MCP_REMOTE_CONFIG_DIR = "${xdg.stateHome}/mcp-auth";
            PKL_CACHE_DIR = "${xdg.cacheHome}/pkl";
          };
          config.systemd.user.sessionVariables = lib.mkIf isLinux (
            lib.mapAttrs (_: v: lib.mkDefault (escapeEnvironmentD v)) (
              resolved
              // paths
              // {
                SESSION_ENV_STAMP = envStamp;
                SESSION_ENV_NAMES = toString sessionNames;
              }
            )
          );

          # --- [DIRECTORIES]

          # mkdir -m sets the mode of directories it creates and leaves existing ones as they are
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
          pkgs,
          ...
        }:
        let
          inherit (config.local) secrets resolvedEnv;
          inherit (config.local.shell)
            nixProfiles
            pathEntries
            prependPath
            sessionEnvStamp
            ;

          # --- [GUI_ENV]

          rows =
            resolvedEnv
            // pathState prependPath pathEntries
            // {
              PATH = lib.concatStringsSep ":" (prependPath ++ pathEntries);
              SESSION_ENV_STAMP = sessionEnvStamp;
              SESSION_ENV_NAMES = toString (builtins.attrNames resolvedEnv);
              SSH_AUTH_SOCK = secrets.sshAgentSocket;
              NIX_PROFILES = nixProfiles;
            };
          allRowNames = lib.attrNames rows ++ secrets.cacheNames;
          guiEnv = pkgs.writeShellApplication {
            name = "gui-env";
            text = ''
              shopt -s array_expand_once inherit_errexit
              enable mkdir chmod
              ledger=${lib.escapeShellArg "${config.xdg.stateHome}/gui-setenv/gui-env"}
              pairs=(${
                rows
                |> lib.concatMapAttrsStringSep " " (
                  name: value: "${lib.escapeShellArg name} ${lib.escapeShellArg value}"
                )
              })
              declare -A keep=(${
                lib.concatMapStringsSep " " (n: "[${lib.escapeShellArg n}]=1") allRowNames
              })
              cleared=()
              unset ${lib.escapeShellArgs secrets.cacheNames}
              # shellcheck source=/dev/null
              [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || . ${lib.escapeShellArg secrets.sessionCache}
              for k in ${lib.escapeShellArgs secrets.cacheNames}; do
                [[ -n ''${!k-} ]] || { cleared+=("$k"); continue; }
                pairs+=("$k" "''${!k}")
              done
              # Names an earlier generation exported and this one no longer declares
              if [[ -f $ledger ]]; then
                while IFS= read -r k; do
                  [[ -n $k && ! -v keep[$k] ]] || continue
                  cleared+=("$k")
                done <"$ledger"
              fi
              /bin/launchctl setenv "''${pairs[@]}"
              (( ''${#cleared[@]} == 0 )) || /bin/launchctl unsetenv "''${cleared[@]}"
              printf -v expected '%s\n' ${lib.escapeShellArgs allRowNames}
              if [[ ! -f $ledger || $(<"$ledger")$'\n' != "$expected" ]]; then
                [[ -d ''${ledger%/*} ]] || mkdir -p -- "''${ledger%/*}"
                printf '%s' "$expected" >"$ledger"
                chmod 0600 -- "$ledger"
              fi
            '';
          };
        in
        {

          # --- [LAUNCHD]

          # gui-env exports the GUI session via launchctl setenv without bulk per-agent EnvironmentVariables
          config.launchd.agents.gui-env = {
            enable = true;
            config = {
              ProgramArguments = [ (lib.getExe guiEnv) ];
              RunAtLoad = true;
              WatchPaths = [ secrets.sessionCache ];
              ThrottleInterval = 1;
            };
          };
        };
    };
  };
}
