{
  lib,
  mkDerived,
  toolset,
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
          literalSession = lib.filterAttrs (_: v: !lib.hasInfix "$" v) sessionVars;
          inherit (config.local.shell) sessionStamp;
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
              sessionStamp = mkInternal lib.types.str (
                builtins.hashString "sha256" (
                  builtins.toJSON [
                    sessionVars
                    config.home.sessionSearchVariables
                  ]
                )
              );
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
            initExtra = lib.mkOrder 100 ''
              [[ -n ''${IN_NIX_SHELL-} || ''${__HM_SESS_VARS_SOURCED-} == ${sessionStamp} ]] || {
                unset __HM_SESS_VARS_SOURCED
                source ${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh
                ${dedupBashPath "$PATH"}
              }
            '';
          };

          # --- [SESSION_VARIABLES]

          config.home.sessionVariables = toolset.environment // {
            inherit (osConfig.environment.variables)
              GIT_CONFIG_NOSYSTEM
              LESS
              NH_ELEVATION_STRATEGY
              NH_FLAKE
              NH_NO_CHECKS
              NH_NO_VALIDATE
              NIX_PATH
              ;

            # --- [SHELL_AND_CLI]

            LESSHISTFILE = "${xdg.stateHome}/less/history";
            INPUTRC = "${xdg.configHome}/readline/inputrc";

            # --- [SERVICE_CLIENTS]

            COPILOT_HOME = "${xdg.dataHome}/copilot";
            CR_CLI_LOG_FILE = "${xdg.stateHome}/coderabbit/cli.log";
            NOTEBOOKLM_HOME = "${xdg.dataHome}/notebooklm";
            NO_UPDATE_NOTIFIER = "1";
            R2_ENDPOINT = config.local.site.network.cloudflare.r2Endpoint;
            REGCTL_CONFIG = "${xdg.configHome}/regctl/config.json";
            RIVE_ANALYTICS = "0";
            __VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS = host.fqdn;

            # --- [IMAGE]

            CZKAWKA_CONFIG_PATH = "${xdg.configHome}/czkawka";
            CZKAWKA_CACHE_PATH = "${xdg.cacheHome}/czkawka";

            # --- [VIDEO]

            AB_AV1_TEMP_DIR = "${xdg.cacheHome}/ab-av1";
            VLC_MISSING_FONTS = "error";

            # --- [DOCUMENTS]

            TYPST_PACKAGE_PATH = "${xdg.dataHome}/typst/packages";
            TYPST_PACKAGE_CACHE_PATH = "${xdg.cacheHome}/typst/packages";
            PDFCPU_CONFIG_ROOT = xdg.configHome;

            # --- [TOOLCHAINS]

            DYLINT_HOME = "${xdg.cacheHome}/dylint";
            GOCACHE = "${xdg.cacheHome}/go/build";
            GOMODCACHE = "${xdg.cacheHome}/go/mod";
            GOPATH = "${xdg.dataHome}/go";
            MPLCONFIGDIR = "${xdg.cacheHome}/matplotlib";
            GEM_SPEC_CACHE = "${xdg.cacheHome}/gem/specs";
            PKL_CACHE_DIR = "${xdg.cacheHome}/pkl";
            PULUMI_HOME = "${xdg.dataHome}/pulumi";
            MCP_REMOTE_CONFIG_DIR = "${xdg.stateHome}/mcp-auth";
            VCPKG_DISABLE_METRICS = "1";
          };
          config.local.redeploy.cleaners.pulumi = ''
            shopt -s nullglob
            declare -A newest_ver=() newest_dir=()
            plugins=("${xdg.dataHome}/pulumi/plugins"/resource-*)
            for entry in "''${plugins[@]}"; do
              [[ -d $entry && ''${entry##*/} =~ ^(resource-.+)-v([0-9].*)$ ]] || continue
              kind=''${BASH_REMATCH[1]}
              ver=''${BASH_REMATCH[2]}
              key=''${ver%%+*}
              key=''${key/-/\~}
              [[ -z ''${newest_ver[$kind]-} || $(printf '%s\n%s\n' "''${newest_ver[$kind]}" "$key" | ${lib.getExe' pkgs.coreutils "sort"} -V | ${lib.getExe' pkgs.coreutils "tail"} -n 1) == "$key" ]] && {
                newest_ver[$kind]=$key
                newest_dir[$kind]=$entry
              }
            done
            for entry in "''${plugins[@]}"; do
              [[ -d $entry && ''${entry##*/} =~ ^(resource-.+)-v([0-9].*)$ ]] || continue
              [[ $entry == "''${newest_dir[''${BASH_REMATCH[1]}]}" ]] || rm -rf -- "$entry"
            done
          '';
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
            export __HM_SESS_VARS_NAMES=${lib.escapeShellArg (toString sessionVarNames)} __HM_SESS_VARS_SOURCED=${sessionStamp}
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
          pkgs,
          ...
        }:
        let
          inherit (config) xdg;
          expandUser = lib.replaceStrings [ "$USER" ] [ config.home.username ];
          running =
            names:
            "{ ${
              lib.concatMapStringsSep " || " (name: "/usr/bin/pgrep -x ${lib.escapeShellArg name}") names
            }; } >/dev/null 2>&1";
        in
        {
          disabledModules = [ "targets/darwin/terminfo.nix" ];

          # --- [DEFINITIONS]

          local.redeploy.cleaners = {
            clang = ''
              ${
                running [
                  "clang"
                  "clang++"
                  "swift-frontend"
                  "xcodebuild"
                  "SWBBuildService"
                ]
              } ||
                rm -rf -- "$(/usr/bin/getconf DARWIN_USER_CACHE_DIR)clang/ModuleCache"
            '';
            metal = ''
              shopt -s nullglob
              cache=$(/usr/bin/getconf DARWIN_USER_CACHE_DIR)
              ${
                running [
                  "metal"
                  "MTLCompilerService"
                  "xcodebuild"
                  "SWBBuildService"
                ]
              } ||
                rm -rf -- "''${cache}metal-air" "''${cache}com.apple.metal" "''${cache}"com.apple.DeveloperTools/*/Xcode/metal-air
            '';
            xcode = ''
              shopt -s nullglob
              cache=$(/usr/bin/getconf DARWIN_USER_CACHE_DIR)
              active=$(/usr/bin/xcodebuild -version 2>/dev/null | ${lib.getExe pkgs.gnused} -n 's/^Xcode //p; s/^Build version //p' | ${lib.getExe' pkgs.coreutils "paste"} -sd- - || :)
              [[ -z $active ]] || for dir in "''${cache}"com.apple.DeveloperTools/*; do
                [[ ''${dir##*/} == "$active" ]] || rm -rf -- "$dir"
              done
              ${
                running [
                  "xcodebuild"
                  "SWBBuildService"
                  "swift-build"
                  "swift-frontend"
                ]
              } || {
                for cas in "''${cache}"com.apple.DeveloperTools/*/Xcode/CompilationCache.noindex/builtin ${lib.escapeShellArg "${config.home.homeDirectory}/Library/Caches/org.swift.swiftpm/build-cache/builtin"}; do
                  [[ -d $cas ]] || continue
                  /usr/bin/xcrun llvm-cas --cas="$cas" --prune
                done
              }
              ${
                running [
                  "Xcode"
                  "xcodebuild"
                  "SWBBuildService"
                ]
              } || {
                for dir in ${lib.escapeShellArg "${config.home.homeDirectory}/Library/Developer/Xcode/DerivedData"}/*; do
                  [[ -d $dir ]] || continue
                  workspace=$(/usr/bin/plutil -extract WorkspacePath raw "$dir/info.plist" 2>/dev/null || :)
                  [[ -n $workspace && -e $workspace ]] || rm -rf -- "$dir"
                done
              }
              [[ ! -x /usr/bin/xcrun ]] || /usr/bin/xcrun simctl delete unavailable >/dev/null 2>&1 || :
            '';
          };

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
              PLAYWRIGHT_BROWSERS_PATH = "${xdg.cacheHome}/ms-playwright";
              PYMOBILEDEVICE3_NATIVE = "1";
            };
        };
    };
  };
}
