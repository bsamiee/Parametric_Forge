{ mkRustToolchain, ... }:
{

  # --- [DEV] ----------------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      zshCompiled,
      zshOrder,
      ...
    }:
    let
      inherit (config.local) envs;
      inherit (config.local.shell) prependPath;
      homeDir = config.home.homeDirectory;
      trustedDirs = lib.optionals (config.local ? host && config.local ? user) (
        [ config.local.host.devRoot ]
        ++ map (r: "${config.local.host.devRoot}/${r}") (lib.attrNames config.local.user.repositories)
      );

      # --- [PATHS] ----------------------------------------------------------------------

      flakenvBin = lib.getExe pkgs.local.flakenv;
      layoutRoot = "${config.xdg.cacheHome}/flakenv/layouts";
      profileEnvDir = "${config.home.profileDirectory}/etc/profile.d";
      sessionEnvSh = "${profileEnvDir}/session-env.sh";
      agentEnvSh = "${profileEnvDir}/agent-env.sh";
      agentEnvBash5Sh = "${profileEnvDir}/agent-env-bash5.sh";
      sessionCache = config.local.secrets.sessionCache or "${config.xdg.stateHome}/op/session.sh";
      codexConfigFile = "${homeDir}/.codex/config.toml";
      yqBin = lib.getExe pkgs.yq-go;

      # --- [HOOKS] ----------------------------------------------------------------------

      hook = ''
        _flakenv_run() {
          local _patch _rc=0
          _patch=$(command ${lib.escapeShellArg flakenvBin} sync "$@") || _rc=$?
          [[ -z "$_patch" ]] || eval "$_patch"
          return "$_rc"
        }
        _flakenv_leave() { _flakenv_run --leave; }
        _flakenv_sync() {
          [[ -z "''${DIRENV_IN_ENVRC-}''${DIRENV_DISABLE-}''${IN_NIX_SHELL-}" ]] || return 0
          [[ -n "''${HOME-}" || ( -n "''${XDG_CACHE_HOME-}" && -n "''${XDG_STATE_HOME-}" ) ]] || return 0
          _flakenv_run "$@"
        }
        flakenv() {
          command ${lib.escapeShellArg flakenvBin} "$@" || return $?
          case "''${1-}" in
            allow | deny | reload) _flakenv_sync --force ;;
          esac
        }
      '';

      zshHookText = ''
        ${hook}
        autoload -Uz add-zsh-hook
        # Keep the result of a successful cd independent of activation status.
        _flakenv_chpwd() { _flakenv_sync || :; }
        add-zsh-hook chpwd _flakenv_chpwd
      '';

      zshHook = zshCompiled (
        pkgs.writeTextFile {
          name = "flakenv-zsh";
          destination = "/init.zsh";
          text = zshHookText;
        }
      );

      # --- [BASH_AGENT_ENV] -------------------------------------------------------------

      agentEnvShText = ''
        # shellcheck shell=sh
        if [ -n "''${BASH_VERSION-}" ] && [ -z "''${DIRENV_IN_ENVRC-}''${_DF_IN_AGENT_ENV-}''${IN_NIX_SHELL-}''${NIX_GCROOT-}" ]; then
          export _DF_IN_AGENT_ENV=1
          # shellcheck disable=SC2034
          _df_session_before=''${SESSION_ENV_STAMP-}
          # shellcheck disable=SC1091
          if [ -r ${lib.escapeShellArg sessionEnvSh} ]; then . ${lib.escapeShellArg sessionEnvSh}; fi
          # shellcheck disable=SC1091
          if [ -r ${lib.escapeShellArg agentEnvBash5Sh} ]; then . ${lib.escapeShellArg agentEnvBash5Sh}; fi
          unset _DF_IN_AGENT_ENV _df_session_before
        fi
      '';

      agentEnvBash5ShText = ''
        # shellcheck shell=bash
        ${hook}
        _flakenv_bash_sync() {
          _flakenv_sync "$@" || :
          case ''${BASH_VERSION-} in
            [5-9].* | [1-9][0-9]*.*)
              :
              ${config.local.agentEnv}
              ;;
          esac
        }
        cd() { builtin cd "$@" || return; _flakenv_bash_sync; }
        pushd() { builtin pushd "$@" || return; _flakenv_bash_sync; }
        popd() { builtin popd "$@" || return; _flakenv_bash_sync; }
        # shellcheck disable=SC1091
        if [[ -r ${lib.escapeShellArg sessionCache} ]]; then source ${lib.escapeShellArg sessionCache}; fi
        if [[ -n ''${_FLAKENV_ACTIVE_DIR-} && ''${SESSION_ENV_STAMP-} != "''${_df_session_before-}" ]]; then
          _flakenv_bash_sync --force
        else
          _flakenv_bash_sync
        fi
      '';

      agentEnvScripts = pkgs.runCommandLocal "agent-env-profile-d" { } ''
        mkdir -p "$out/etc/profile.d"
        cp ${pkgs.writeText "agent-env.sh" agentEnvShText} "$out/etc/profile.d/agent-env.sh"
        cp ${pkgs.writeText "agent-env-bash5.sh" agentEnvBash5ShText} "$out/etc/profile.d/agent-env-bash5.sh"
      '';
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local = {
        envs = {
          trustedPrefixes = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = trustedDirs;
          };
          cacheRetentionDays = lib.mkOption {
            type = lib.types.ints.positive;
            default = 14;
          };
          scripts = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            internal = true;
            readOnly = true;
            default = {
              zshHook = zshHookText;
              agentEnvSh = agentEnvShText;
              agentEnvBash5Sh = agentEnvBash5ShText;
            };
          };
        };
        # Retained solely for Stage 1–2 mise.nix coexistence; deleted in Wave F
        agentEnv = lib.mkOption {
          type = lib.types.lines;
          default = "";
        };
      };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.redeploy.cleaners = {
        cargo-gc = {
          tier = "deep";
          command = ''
            ${
              lib.getExe' (mkRustToolchain pkgs {
                channel = "nightly";
                profile = "minimal";
              }) "cargo"
            } -Zgc clean gc --max-src-age="7 days"
          '';
        };
        flakenv-layouts = {
          tier = "deep";
          command = ''
            (
              shopt -s nullglob
              enable -f stat stat 2>/dev/null || :
              declare -A _st=()
              declare -a _stale=()
              for _d in ${lib.escapeShellArg layoutRoot}/*/; do
                [[ -d "$_d" && ! -L "''${_d}gcroot" ]] || continue
                ! stat -A _st -- "$_d" 2>/dev/null || (( EPOCHSECONDS - _st[mtime] <= 3600 )) || _stale+=("$_d")
              done
              (( ''${#_stale[@]} == 0 )) || rm -rf -- "''${_stale[@]}"
            )
          '';
        };
        claude-session-env = {
          tier = "fast";
          unlessRunning = "claude";
          prune."${homeDir}/.claude/session-env" = 7;
        };
        codex-rollouts = {
          tier = "deep";
          unlessRunning = "codex";
          prune = {
            "${homeDir}/.codex/sessions" = envs.cacheRetentionDays;
            "${homeDir}/.codex/archived_sessions" = envs.cacheRetentionDays;
          };
        };
      };

      config.local.jsonPatches = {
        claude-settings = {
          file = "${homeDir}/.claude/settings.json";
          create = true;
          path = [ "env" ];
          patch = {
            CLAUDE_CODE_SHELL = lib.getExe pkgs.bashInteractive;
            USE_BUILTIN_RIPGREP = "0";
          };
        };
        claude-trust = {
          file = "${homeDir}/.claude.json";
          create = true;
          expr = "reduce $patch[] as $d (.; .projects[$d] = ((.projects[$d] // {}) + {hasTrustDialogAccepted: true}))";
          patch = trustedDirs;
        };
        antigravity-trust = {
          file = "${homeDir}/.gemini/antigravity-cli/settings.json";
          create = false;
          expr = ".trustedWorkspaces = (((.trustedWorkspaces // []) + $patch) | unique)";
          patch = trustedDirs;
        };
      };

      config.local.activationStamps.codexConfig = {
        paths = [ (lib.escapeShellArg codexConfigFile) ];
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [
        pkgs.local.flakenv
        pkgs.direnv # Retained strictly as fallback when flakenv encounters a 3rd-party .envrc
        agentEnvScripts
      ];

      # --- [SESSION_VARIABLES] ----------------------------------------------------------

      config.home.sessionVariables = {
        BASH_ENV = agentEnvSh;
        FLAKENV_TRUSTED_PREFIXES = lib.concatStringsSep ":" envs.trustedPrefixes;
        FLAKENV_PATH_PRIORITY = lib.concatStringsSep ":" prependPath;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      config.home.activation.codexConfig =
        let
          codexSet = lib.concatStringsSep " | " (
            [
              "del(.shell_environment_policy.set.BASH_ENV)"
            ]
            ++ map (d: ''.projects[${builtins.toJSON d}].trust_level = "trusted"'') trustedDirs
          );
          codexCheck = lib.concatStringsSep " and " (
            [
              "(.shell_environment_policy.set | has(\"BASH_ENV\") | not)"
            ]
            ++ map (d: "(.projects[${builtins.toJSON d}].trust_level == \"trusted\")") trustedDirs
          );
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          enable -f mktemp mktemp 2>/dev/null || :
          enable -f rm rm 2>/dev/null || :
          _file=${lib.escapeShellArg codexConfigFile}
          _yq_expr=${lib.escapeShellArg codexSet}
          if [[ -f "$_file" ]]; then
            if [[ ! -w "$_file" || -L "$_file" ]]; then
              _stamp_write=0
            elif ! ${yqBin} -p toml -o json -e ${lib.escapeShellArg codexCheck} "$_file" >/dev/null 2>&1; then
              if [[ -v DRY_RUN ]]; then
                printf 'update %s\n' "$_file"
              else
                _current=$(<"$_file")
                _tmp=''${ mktemp "$_file.XXXXXX"; }
                cp -p -- "$_file" "$_tmp"
                if ${yqBin} -p toml -o toml "$_yq_expr" "$_file" >"$_tmp" && [[ $(<"$_file") == "$_current" ]]; then
                  mv -f -- "$_tmp" "$_file"
                else
                  rm -f -- "$_tmp"
                  _stamp_write=0
                fi
              fi
            fi
          elif [[ -v DRY_RUN ]]; then
            printf 'create %s\n' "$_file"
          else
            [[ -d "''${_file%/*}" ]] || install -d -m 700 -- "''${_file%/*}"
            _tmp=''${ mktemp "$_file.XXXXXX"; }
            if ${yqBin} -n -o toml "$_yq_expr" >"$_tmp"; then
              chmod 600 -- "$_tmp"
              mv -f -- "$_tmp" "$_file"
            else
              rm -f -- "$_tmp"
              exit 1
            fi
          fi
        '';

      # --- [ZSH_INIT] -------------------------------------------------------------------

      config.programs.zsh = {
        envExtra = lib.mkOrder zshOrder.env.direnv ''
          source ${zshHook}/init.zsh
          _flakenv_sync || :
        '';
        initContent = lib.mkOrder zshOrder.direnv ''
          add-zsh-hook precmd _flakenv_chpwd
        '';
      };
    };
}
