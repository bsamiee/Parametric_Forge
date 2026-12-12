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
      angrrBin = lib.getExe pkgs.angrr;
      layoutRoot = "${config.xdg.cacheHome}/flakenv/layouts";
      fastRoot = "${config.xdg.cacheHome}/flakenv/fast";
      profileEnvDir = "${config.home.profileDirectory}/etc/profile.d";
      sessionEnvSh = "${profileEnvDir}/session-env.sh";
      agentEnvSh = "${profileEnvDir}/agent-env.sh";
      agentEnvBash5Sh = "${profileEnvDir}/agent-env-bash5.sh";
      sessionCache = config.local.secrets.sessionCache or "${config.xdg.stateHome}/op/session.sh";
      codexConfigFile = "${homeDir}/.codex/config.toml";
      yqBin = lib.getExe pkgs.yq-go;

      # --- [HOOK_HELPERS] ---------------------------------------------------------------

      mkHookCore =
        {
          exportShell,
          saveBranch,
          defaultCheck,
          pathPrepend,
          fastGuard,
          statCmd,
          findRootBlock,
          findTargetStmt,
          statLocals,
        }:
        ''
          _flakenv_save() {
            local k=$1
            [[ " ''${_FLAKENV_SAVED-} " == *" $k "* ]] && return 0
            _FLAKENV_SAVED+="''${_FLAKENV_SAVED:+ }$k"
            # Clean unset restore avoids mkhl.direnv "" empty-string leaks
            ${saveBranch}
          }
          _df_p() { _flakenv_save PATH; ${pathPrepend}; export _FLAKENV_ACTIVE_BIN="$1"; }
          _df_e() { _flakenv_save "$1"; export "$1=$2"; }
          _df_d() { ${defaultCheck} || { _flakenv_save "$1"; export "$1=$2"; }; }
          _df_u() { _flakenv_save "$1"; unset "$1"; }
          _flakenv_leave() {
            [[ -n "''${_FLAKENV_ACTIVE_DIR-}" ]] || return 0
            eval "''${_FLAKENV_UNDO-}"
            unset _FLAKENV_ACTIVE_DIR _FLAKENV_ACTIVE_STAMP _FLAKENV_ACTIVE_BIN _FLAKENV_UNDO _FLAKENV_SAVED
          }
          _flakenv_stamp() {
            local w=""
            ${statLocals}
            REPLY=""
            for w in "$@"; do
              if ${statCmd} st -- "$w" 2>/dev/null; then
                REPLY+="''${st[mtime]}:''${st[inode]}:''${st[size]}|"
              else
                REPLY+="missing|"
              fi
            done
          }
          _flakenv_resolve_fast() {
            local rel=$1 f=$2 _df_rs="" _df_attr="" REPLY=""
            local -a _df_rw=()
            ${fastGuard} || return 1
            # shellcheck disable=SC1090
            source "$f"
            _flakenv_stamp "''${_df_rw[@]}"
            [[ "$REPLY" == "$_df_rs" ]] || return 1
            _df_route "$rel"
            [[ -n "$_df_attr" ]] || return 1
            _flakenv_attr="$_df_attr"
          }
          _flakenv_try_fast() {
            local target=$1 f=$2 _df_l="" _df_s="" REPLY=""
            local -a _df_w=()
            ${fastGuard} || return 1
            # shellcheck disable=SC1090
            source "$f"
            _flakenv_stamp "''${_df_w[@]}"
            [[ "$REPLY" == "$_df_s" ]] || return 1
            if [[ -n "$_df_l" && -d "$_df_l" ]] && (( EPOCHSECONDS - ''${_FLAKENV_TOUCH_CHK[$_df_l]:-0} > 3600 )); then
              _FLAKENV_TOUCH_CHK[$_df_l]=$EPOCHSECONDS
              local -A _tst=()
              if ! ${statCmd} _tst -- "$_df_l/.touched" 2>/dev/null || (( EPOCHSECONDS - _tst[mtime] > 86400 )); then
                ( exec 3>&- 4>&- 5>&- 6>&- 7>&- 8>&- 9>&-; "$_FLAKENV_ANGRR" touch --silent "$_df_l" && : >"$_df_l/.touched" ) </dev/null >/dev/null 2>&1 &
              fi
            fi
            # Verify $PATH still retains active env bin prefix (catches Codex snapshot / path scrubs)
            if [[ "''${_FLAKENV_ACTIVE_DIR-}" == "$target" && "''${_FLAKENV_ACTIVE_STAMP-}" == "$REPLY" ]]; then
              [[ -z "''${_FLAKENV_ACTIVE_BIN-}" || ":$PATH:" == *":$_FLAKENV_ACTIVE_BIN:"* ]] && return 0
            fi
            _flakenv_leave
            _FLAKENV_UNDO="" _FLAKENV_SAVED=""
            _df_enter
            export _FLAKENV_ACTIVE_DIR="$target" _FLAKENV_ACTIVE_STAMP="$REPLY" _FLAKENV_UNDO _FLAKENV_SAVED
          }
          ${findRootBlock}
          _flakenv_sync_core() {
            local target="" rel="" enc="" rf="" f="" _flakenv_attr="" vars="" rc=0
            ${findTargetStmt}
            if [[ -z "$target" ]]; then
              _FLAKENV_DENIED_DIR=""
              _flakenv_leave
              return 0
            fi
            enc=''${target//\%/%%}
            enc=''${enc//\//%}
            rf="$_FLAKENV_ROOT/$enc.routes"
            if _flakenv_resolve_fast "$rel" "$rf"; then
              f="$_FLAKENV_ROOT/$enc@$_flakenv_attr.env"
              _flakenv_try_fast "$target#$_flakenv_attr" "$f" && { _FLAKENV_DENIED_DIR=""; return 0; }
            fi
            [[ "''${_FLAKENV_DENIED_DIR-}" == "$target" ]] && return 0
            _flakenv_leave
            vars=$(env -u BASH_ENV "$_FLAKENV_BIN" export ${exportShell}) || rc=$?
            if (( rc == 0 )) && _flakenv_resolve_fast "$rel" "$rf"; then
              f="$_FLAKENV_ROOT/$enc@$_flakenv_attr.env"
              if _flakenv_try_fast "$target#$_flakenv_attr" "$f"; then
                _FLAKENV_DENIED_DIR=""
                return 0
              fi
            fi
            if (( rc != 0 )); then
              [[ -z "$vars" ]] || eval "$vars"
              [[ -n "''${FLAKENV_DID_FALLBACK-}" ]] || _FLAKENV_DENIED_DIR="$target"
              return "$rc"
            fi
            _FLAKENV_DENIED_DIR=""
            [[ -z "$vars" ]] || eval "$vars"
          }
          _flakenv_sync() {
            [[ -z "''${DIRENV_IN_ENVRC-}" && -z "''${DIRENV_DISABLE-}" && -z "''${_FLAKENV_IN_HOOK-}" ]] || return 0
            [[ -z "''${IN_NIX_SHELL-}" || -n "''${_FLAKENV_ACTIVE_DIR-}" ]] || return 0
            local _FLAKENV_IN_HOOK=1 _rc=0
            _flakenv_sync_core || _rc=$?
            ${lib.optionalString (prependPath != [ ]) "_flakenv_pin_priority"}
            return "$_rc"
          }
          flakenv() {
            local _rc=0
            command "$_FLAKENV_BIN" "$@" || _rc=$?
            case "''${1-}" in
              allow | deny | reload)
                _FLAKENV_DENIED_DIR=""
                unset _FLAKENV_ACTIVE_STAMP
                _flakenv_sync || :
                ;;
            esac
            return "$_rc"
          }
        '';

      # --- [ZSH_FAST_PATH] --------------------------------------------------------------

      zshHookText = ''
        typeset -g _FLAKENV_ROOT=${lib.escapeShellArg fastRoot}
        typeset -g _FLAKENV_BIN=${lib.escapeShellArg flakenvBin}
        typeset -g _FLAKENV_ANGRR=${lib.escapeShellArg angrrBin}
        typeset -g _FLAKENV_DENIED_DIR=""
        typeset -gA _FLAKENV_TOUCH_CHK=()
        ${lib.optionalString (prependPath != [ ]) ''
          _flakenv_pin_priority() {
            local -a _prio=(${lib.escapeShellArgs prependPath})
            path=($_prio ''${path:|_prio})
          }
        ''}
        ${mkHookCore {
          exportShell = "zsh";
          saveBranch = ''if (( ''${(P)+k} )); then _FLAKENV_UNDO+="export $k=''${(qqP)k}; "; else _FLAKENV_UNDO+="unset $k; "; fi'';
          defaultCheck = ''[[ -n "''${(P)1-}" ]]'';
          pathPrepend = ''path=("$@" $path)'';
          fastGuard = ''[[ -r "$f" ]]'';
          statLocals = "zmodload -F zsh/stat b:zstat\nzmodload zsh/datetime\nlocal -A st";
          statCmd = "zstat -H";
          findRootBlock = "";
          findTargetStmt = ''
            local pwd_p=''${PWD:P} d=''${PWD:P}
            while [[ "$d" != / && "$d" != "$HOME" ]]; do
              if [[ -f "$d/flake.nix" && -f "$d/flake.lock" ]] || [[ -f "$d/.envrc" ]]; then target="$d"; break; fi
              d=''${d:h}
            done
            if [[ -n "$target" ]]; then
              rel=''${pwd_p#"$target"}
              rel=''${rel#/}
            fi
          '';
        }}
        # Self-contained for Codex snapshot capture (typeset -f) with literal zstat load inside
        chpwd() {
          zmodload -F zsh/stat b:zstat
          _FLAKENV_DENIED_DIR=""
          _flakenv_sync
        }
      '';
      zshFast = zshCompiled (
        pkgs.writeTextFile {
          name = "flakenv-fast-zsh";
          destination = "/init.zsh";
          text = zshHookText;
        }
      );

      # --- [BASH_AGENT_ENV] -------------------------------------------------------------

      agentEnvShText = ''
        # shellcheck shell=sh
        if [ -z "''${DIRENV_IN_ENVRC-}" ] && [ -z "''${_DF_IN_AGENT_ENV-}" ]; then
          if [ "''${_DF_LOADED_PID-}" != "$$" ] || [ "''${_DF_LOADED_PWD-}" != "$PWD" ]; then
            export _DF_IN_AGENT_ENV=1
            _df_old_ses=''${SESSION_ENV_STAMP-}
            if [ -r ${lib.escapeShellArg sessionEnvSh} ]; then
              # shellcheck disable=SC1091
              . ${lib.escapeShellArg sessionEnvSh}
            fi
            if [ -n "$_df_old_ses" ] && [ "$_df_old_ses" != "''${SESSION_ENV_STAMP-}" ]; then
              unset _FLAKENV_ACTIVE_STAMP
            fi
            unset _df_old_ses
            if [ -n "''${BASH_VERSION-}" ]; then
              case ''${BASH_VERSION%%.*} in
                [5-9]|[1-9][0-9]*)
                  if [ -r ${lib.escapeShellArg agentEnvBash5Sh} ]; then
                    # shellcheck disable=SC1091
                    . ${lib.escapeShellArg agentEnvBash5Sh}
                  fi
                  ;;
              esac
            fi
            _DF_LOADED_PID=$$
            _DF_LOADED_PWD=$PWD
            unset _DF_IN_AGENT_ENV
          fi
        fi
      '';

      agentEnvBash5ShText = ''
        # shellcheck shell=bash
        _FLAKENV_HAS_STAT=0
        if enable -f stat stat 2>/dev/null; then
          _FLAKENV_HAS_STAT=1
        fi
        _FLAKENV_ROOT=${lib.escapeShellArg fastRoot}
        _FLAKENV_BIN=${lib.escapeShellArg flakenvBin}
        _FLAKENV_ANGRR=${lib.escapeShellArg angrrBin}
        _FLAKENV_DENIED_DIR=""
        _FLAKENV_REL=""
        declare -A _FLAKENV_TOUCH_CHK=()
        ${lib.optionalString (prependPath != [ ]) ''
          _flakenv_pin_priority() {
            local -a _prio=(${lib.escapeShellArgs prependPath})
            local p="''${PATH:+:$PATH:}" d="" prefix=""
            for d in "''${_prio[@]}"; do
              while [[ "$p" == *":$d:"* ]]; do
                p=''${p//":$d:"/:}
              done
              prefix+="''${prefix:+:}$d"
            done
            p=''${p#:}
            p=''${p%:}
            export PATH="$prefix''${p:+:$p}"
          }
        ''}
        ${mkHookCore {
          exportShell = "bash";
          saveBranch = ''if [[ -v $k ]]; then _FLAKENV_UNDO+="export $k=''${!k@Q}; "; else _FLAKENV_UNDO+="unset $k; "; fi'';
          defaultCheck = ''[[ -n "''${!1-}" ]]'';
          pathPrepend = ''local IFS=:; export PATH="$*''${PATH:+:$PATH}"'';
          fastGuard = ''(( _FLAKENV_HAS_STAT )) && [[ -r "$f" ]]'';
          statLocals = "local -A st=()";
          statCmd = "stat -A";
          findRootBlock = ''
            _flakenv_find_root() {
              local pwd_p="" d=""
              pwd_p=''${ pwd -P; }
              d="$pwd_p"
              while [[ -n "$d" && "$d" != "''${HOME-}" && "$d" != / ]]; do
                if [[ -f "$d/flake.nix" && -f "$d/flake.lock" ]] || [[ -f "$d/.envrc" ]]; then
                  REPLY="$d"
                  _FLAKENV_REL=''${pwd_p#"$d"}
                  _FLAKENV_REL=''${_FLAKENV_REL#/}
                  return 0
                fi
                d=''${d%/*}
              done
              REPLY=""
              _FLAKENV_REL=""
              return 1
            }
          '';
          findTargetStmt = ''local REPLY=""; if _flakenv_find_root; then target="$REPLY"; rel="$_FLAKENV_REL"; fi'';
        }}
        cd() { builtin cd "$@" || return; _FLAKENV_DENIED_DIR=""; _flakenv_sync || :; }
        pushd() { builtin pushd "$@" || return; _FLAKENV_DENIED_DIR=""; _flakenv_sync || :; }
        popd() { builtin popd "$@" || return; _FLAKENV_DENIED_DIR=""; _flakenv_sync || :; }
        if [[ -r ${lib.escapeShellArg sessionCache} ]]; then
          # shellcheck disable=SC1091
          source ${lib.escapeShellArg sessionCache}
        fi
        _flakenv_sync || :
        ${config.local.agentEnv}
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
            default = [ "/" ];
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
        flakenv-fast = {
          tier = "fast";
          prune.${fastRoot} = envs.cacheRetentionDays;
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
                if stat -A _st -- "$_d" 2>/dev/null && (( EPOCHSECONDS - _st[mtime] > 3600 )); then
                  _stale+=("$_d")
                fi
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
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      config.home.activation.codexConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        enable -f mktemp mktemp 2>/dev/null || :
        enable -f rm rm 2>/dev/null || :
        _file=${lib.escapeShellArg codexConfigFile}
        _yq_expr=${
          lib.escapeShellArg (
            lib.concatStringsSep " | " (
              [
                "del(.shell_environment_policy.set.BASH_ENV)"
                ".features.shell_snapshot = false"
              ]
              ++ map (d: ''.projects[${builtins.toJSON d}].trust_level = "trusted"'') trustedDirs
            )
          )
        }
        if [[ -f "$_file" ]]; then
          if [[ ! -w "$_file" || -L "$_file" ]]; then
            _stamp_write=0
          elif ! ${yqBin} -p toml -o json -e ${
            lib.escapeShellArg (
              lib.concatStringsSep " and " (
                [
                  "(.shell_environment_policy.set | has(\"BASH_ENV\") | not)"
                  "(.features.shell_snapshot == false)"
                ]
                ++ map (d: "(.projects[${builtins.toJSON d}].trust_level == \"trusted\")") trustedDirs
              )
            )
          } "$_file" >/dev/null 2>&1; then
            if [[ -v DRY_RUN ]]; then
              printf 'update %s\n' "$_file"
            else
              _current=$(<"$_file")
              _tmp=''${ mktemp "$_file.XXXXXX"; }
              cp -p -- "$_file" "$_tmp"
              if ${yqBin} -p toml -o toml "$_yq_expr" "$_file" >"$_tmp" \
                 && [[ $(<"$_file") == "$_current" ]]; then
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
          source ${zshFast}/init.zsh
          _flakenv_sync
        '';
        initContent = lib.mkOrder zshOrder.direnv ''
          add-zsh-hook precmd _flakenv_sync
        '';
      };
    };
}
