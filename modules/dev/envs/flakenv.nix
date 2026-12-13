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
      inherit (config.local.shell) prependPath sessionEnvPkg sessionEnvStamp;
      homeDir = config.home.homeDirectory;
      trustedDirs = lib.optionals (config.local ? host && config.local ? user) (
        [ config.local.host.devRoot ]
        ++ map (r: "${config.local.host.devRoot}/${r}") (lib.attrNames config.local.user.repositories)
      );

      # --- [PATHS] ----------------------------------------------------------------------

      # Open shells follow the selected generation after the previous one is collected.
      flakenvBin = "${config.home.profileDirectory}/bin/${pkgs.local.flakenv.meta.mainProgram}";
      profileEnvDir = "${config.home.profileDirectory}/etc/profile.d";
      sessionEnvSh = "${sessionEnvPkg}/etc/profile.d/session-env.sh";
      agentEnvSh = "${profileEnvDir}/agent-env.sh";
      sessionCache = config.local.secrets.sessionCache or "${config.xdg.stateHome}/op/session.sh";
      codexConfigFile = "${homeDir}/.codex/config.toml";
      yqBin = lib.getExe pkgs.yq-go;

      # --- [HOOKS] ----------------------------------------------------------------------

      # Both Codex and Claude run plugin hooks in the project's cwd using the host toolchain.
      skipActivation = "\${DIRENV_IN_ENVRC-}\${DIRENV_DISABLE-}\${IN_NIX_SHELL-}\${CLAUDE_PLUGIN_ROOT-}";
      staleLayer =
        "[[ -n \${_FLAKENV_ACTIVE_DIR-}\${DIRENV_DIFF-} && \${SESSION_ENV_STAMP-} != ${sessionEnvStamp} &&"
        + " -z ${skipActivation} ]]";
      hook = ''
        # A launcher can pass its own open profile. Replace it with a shell-local descriptor.
        if [[ -n ''${_flakenv_fd-} ]]; then
          if { [[ /dev/fd/$_flakenv_fd -ef /dev/fd/0 ]]; } 2>/dev/null <"''${_FLAKENV_GCROOT-}"; then
            _flakenv_open "$_FLAKENV_GCROOT" || return "$?"
            exec {_flakenv_fd}<&-
          fi
          unset _flakenv_fd
          _flakenv_fd=''${_flakenv_next-}
          unset _flakenv_next
        fi
        _flakenv_run() {
          local _patch _rc=0 _flakenv_next
          _patch=$(command ${lib.escapeShellArg flakenvBin} sync "$@") || _rc=$?
          [[ -z $_patch ]] || eval "$_patch" || return "$?"
          # An inherited layer can already be current when a child shell starts.
          if [[ -n ''${_FLAKENV_GCROOT-} && -z ''${_flakenv_fd-} ]]; then
            _flakenv_open "$_FLAKENV_GCROOT" || return "$?"
            _flakenv_fd=$_flakenv_next
          fi
          return "$_rc"
        }
        _flakenv_leave() { _flakenv_run --leave; }
        _flakenv_sync() {
          [[ -z "${skipActivation}" ]] || return 0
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
        _flakenv_open() {
          zmodload zsh/system && sysopen -r -o cloexec -u _flakenv_next "$1"
        }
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
        # shellcheck shell=bash
        [[ -n ''${BASH_VERSION-} && -z ''${DIRENV_IN_ENVRC-}''${_DF_IN_AGENT_ENV-}''${IN_NIX_SHELL-}''${NIX_GCROOT-} ]] || return 0
        export _DF_IN_AGENT_ENV=1
        # The fdflags loadable matches only the bash it was built with; other shells keep the descriptor inheritable.
        _flakenv_open() {
          exec {_flakenv_next}<"$1" || return "$?"
          [[ $BASH -ef ${pkgs.bashInteractive}/bin/bash ]] || return 0
          type -t fdflags >/dev/null || enable -f ${pkgs.bashInteractive}/lib/bash/fdflags fdflags || return "$?"
          fdflags -s +cloexec "$_flakenv_next"
        }
        ${hook}
        if ${staleLayer}; then _flakenv_leave || :; fi
        # shellcheck disable=SC1091
        source ${lib.escapeShellArg sessionEnvSh}
        # shellcheck disable=SC1091
        if [[ -r ${lib.escapeShellArg sessionCache} ]]; then source ${lib.escapeShellArg sessionCache}; fi

        cd() { builtin cd "$@" || return; _flakenv_sync || :; }
        pushd() { builtin pushd "$@" || return; _flakenv_sync || :; }
        popd() { builtin popd "$@" || return; _flakenv_sync || :; }
        _flakenv_sync || :
        unset _DF_IN_AGENT_ENV
      '';

      agentEnv = pkgs.writeTextFile {
        name = "agent-env";
        destination = "/etc/profile.d/agent-env.sh";
        text = agentEnvShText;
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.envs = {
        trustedPrefixes = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = trustedDirs;
        };
        scripts = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          internal = true;
          readOnly = true;
          default = {
            zshHook = zshHookText;
            agentEnvSh = agentEnvShText;
          };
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
          command = "${lib.getExe pkgs.local.flakenv} prune";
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
          expr = "reduce $patch[] as $d (.; .projects[$d] |= ({hasTrustDialogAccepted: true} + (. // {})))";
          patch = trustedDirs;
        };
        antigravity-trust = {
          file = "${homeDir}/.gemini/antigravity-cli/settings.json";
          create = false;
          expr = "{trustedWorkspaces: ($patch | unique)} + .";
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
        agentEnv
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
              # Codex's core subprocess environment omits BASH_ENV.
              "(.shell_environment_policy.set.BASH_ENV |= (. // ${builtins.toJSON agentEnvSh}))"
            ]
            ++ map (d: ''(.projects[${builtins.toJSON d}].trust_level |= (. // "trusted"))'') trustedDirs
          );
          codexCheck = lib.concatStringsSep " and " (
            [
              "(.shell_environment_policy.set | has(\"BASH_ENV\"))"
            ]
            ++ map (d: "(.projects[${builtins.toJSON d}] | has(\"trust_level\"))") trustedDirs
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
        envExtra = lib.mkMerge [
          (lib.mkOrder zshOrder.env.flakenvRebase ''
            if ${staleLayer}; then
              source ${zshHook}/init.zsh
              _flakenv_leave || :
            fi
          '')
          (lib.mkOrder zshOrder.env.flakenv ''
            (( $+functions[_flakenv_sync] )) || source ${zshHook}/init.zsh
            _flakenv_sync || :
          '')
        ];
        initContent = lib.mkOrder zshOrder.flakenv ''
          add-zsh-hook precmd _flakenv_chpwd
        '';
      };
    };
}
