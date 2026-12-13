{ inputs, ... }:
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
      inherit (config.local.shell) sessionEnvPkg sessionEnvStamp;
      homeDir = config.home.homeDirectory;
      trustedDirs = lib.optionals (config.local ? host && config.local ? user) (
        [ config.local.host.devRoot ]
        ++ map (r: "${config.local.host.devRoot}/${r}") (lib.attrNames config.local.user.repositories)
      );

      # --- [PATHS] ----------------------------------------------------------------------

      # Open shells follow the selected generation after the previous one is collected
      flakenvBin = "${config.home.profileDirectory}/bin/${pkgs.local.flakenv.meta.mainProgram}";
      agentEnvSh = "${config.home.profileDirectory}/etc/profile.d/agent-env.sh";
      sessionCache = config.local.secrets.sessionCache or "${config.xdg.stateHome}/op/session.sh";
      codexConfigFile = "${homeDir}/.codex/config.toml";

      # --- [HOOKS] ----------------------------------------------------------------------

      # Codex and Claude run plugin hooks in the project's cwd on the host toolchain
      skipActivation = "\${IN_NIX_SHELL-}\${CLAUDE_PLUGIN_ROOT-}";
      staleLayer = "[[ -n \${_FLAKENV_ACTIVE_DIR-} && \${SESSION_ENV_STAMP-} != ${sessionEnvStamp} && -z ${skipActivation} ]]";
      hook = ''
        # Launcher-passed profile descriptor becomes a shell-local one
        [[ -z ''${_flakenv_fd-} ]] || {
          { [[ /dev/fd/$_flakenv_fd -ef /dev/fd/0 ]]; } 2>/dev/null <"''${_FLAKENV_GCROOT-}" &&
            { _flakenv_open "$_FLAKENV_GCROOT" || return; exec {_flakenv_fd}<&-; }
          _flakenv_fd=''${_flakenv_next-}
          unset _flakenv_next
        }
        _flakenv_run() {
          local _patch _rc=0 _flakenv_next
          _patch=$(command ${lib.escapeShellArg flakenvBin} sync "$@") || _rc=$?
          [[ -z $_patch ]] || eval "$_patch" || return
          # Inherited layer can already be current when a child shell starts
          [[ -z ''${_FLAKENV_GCROOT-} || -n ''${_flakenv_fd-} ]] ||
            { _flakenv_open "$_FLAKENV_GCROOT" || return; _flakenv_fd=$_flakenv_next; }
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

      zshHook = zshCompiled (
        pkgs.writeTextDir "init.zsh" ''
          _flakenv_open() {
            zmodload zsh/system && sysopen -r -o cloexec -u _flakenv_next "$1"
          }
          ${hook}
          autoload -Uz add-zsh-hook
          # Successful cd keeps its status whatever activation returns
          _flakenv_chpwd() { _flakenv_sync || :; }
          add-zsh-hook chpwd _flakenv_chpwd
        ''
      );

      # --- [BASH_AGENT_ENV] -------------------------------------------------------------

      agentEnv = pkgs.writeTextDir "etc/profile.d/agent-env.sh" ''
        # shellcheck shell=bash
        # BASH_ENV reaches every bash, macOS /bin/bash 3.2 included, which lacks {var} redirection
        [[ -n ''${BASH_VERSION-} ]] && (( BASH_VERSINFO[0] >= 5 )) && [[ -z ''${_DF_IN_AGENT_ENV-}''${IN_NIX_SHELL-}''${NIX_GCROOT-} ]] || return 0
        export _DF_IN_AGENT_ENV=1
        # fdflags loads only into the bash it was built with, other shells keep the descriptor inheritable
        _flakenv_open() {
          exec {_flakenv_next}<"$1" || return
          [[ $BASH -ef ${pkgs.bashInteractive}/bin/bash ]] || return 0
          type -t fdflags >/dev/null || enable -f ${pkgs.bashInteractive}/lib/bash/fdflags fdflags || return
          fdflags -s +cloexec "$_flakenv_next"
        }
        ${hook}
        ${staleLayer} && _flakenv_leave || :
        # shellcheck source=/dev/null
        source ${lib.escapeShellArg "${sessionEnvPkg}/etc/profile.d/session-env.sh"}
        # shellcheck source=/dev/null
        [[ ! -r ${lib.escapeShellArg sessionCache} ]] || source ${lib.escapeShellArg sessionCache}
        ${lib.concatMapStrings
          (verb: ''
            ${verb}() { builtin ${verb} "$@" || return; _flakenv_sync || :; }
          '')
          [
            "cd"
            "pushd"
            "popd"
          ]
        }
        _flakenv_sync || :
        unset _DF_IN_AGENT_ENV
      '';

      # Codex's core subprocess environment omits BASH_ENV, and its trust prompt precedes every repository
      codexKeys = [
        {
          path = ".shell_environment_policy.set";
          key = "BASH_ENV";
          value = agentEnvSh;
        }
      ]
      ++ map (dir: {
        path = ".projects[${builtins.toJSON dir}]";
        key = "trust_level";
        value = "trusted";
      }) trustedDirs;
      codexPatch = lib.concatMapStringsSep " | " (
        row: "${row.path}.${row.key} |= (. // ${builtins.toJSON row.value})"
      ) codexKeys;
      codexCheck = lib.concatMapStringsSep " and " (row: "(${row.path} | has(\"${row.key}\"))") codexKeys;
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.redeploy.cleaners = {
        cargo-gc.command = ''
          ${
            lib.getExe' (inputs.rust-overlay.lib.mkRustBin { } pkgs).nightly.latest.minimal "cargo"
          } -Zgc clean gc --max-src-age="7 days"
        '';
        # Shell root unused for two weeks releases its closure, flakenv renews its mtime on every use
        flakenv-layouts.command = ''
          fd --hidden --no-ignore --type l --max-depth 2 --changed-before 14d '^gcroot$' ${lib.escapeShellArg "${config.xdg.cacheHome}/flakenv/layouts"} -X rm -f --
          ${lib.getExe pkgs.local.flakenv} prune
        '';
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
          expr = "{trustedWorkspaces: ($patch | unique)} + .";
          patch = trustedDirs;
        };
      };

      config.local.activationStamps.codexConfig.paths = [ (lib.escapeShellArg codexConfigFile) ];

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [
        pkgs.local.flakenv
        agentEnv
      ];

      # --- [SESSION_VARIABLES] ----------------------------------------------------------

      config.home.sessionVariables = {
        BASH_ENV = agentEnvSh;
        FLAKENV_TRUSTED_PREFIXES = lib.concatStringsSep ":" trustedDirs;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Rewrites Codex's TOML only while a desired value is missing, keeping a concurrent edit
      config.home.activation.codexConfig =
        let
          yq = lib.getExe pkgs.yq-go;
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          _codex_update() {
            install -d -m 700 -- "''${1%/*}"
            _current=$(cat -- "$1" 2>/dev/null) || :
            _tmp=$(mktemp "$1.XXXXXX")
            ${yq} -p toml -o toml ${lib.escapeShellArg codexPatch} <<<"$_current" >"$_tmp" &&
              [[ $(cat -- "$1" 2>/dev/null) == "$_current" ]] &&
              chmod 600 -- "$_tmp" && mv -f -- "$_tmp" "$1" ||
              { rm -f -- "$_tmp"; _stamp_write=0; }
          }
          _file=${lib.escapeShellArg codexConfigFile}
          [[ -L $_file ]] || ${yq} -p toml -e ${lib.escapeShellArg codexCheck} "$_file" &>/dev/null || run _codex_update "$_file"
        '';

      # --- [ZSH_INIT] -------------------------------------------------------------------

      config.programs.zsh = {
        envExtra = lib.mkMerge [
          (lib.mkOrder zshOrder.env.flakenvRebase ''
            ${staleLayer} && { source ${zshHook}/init.zsh; _flakenv_leave || :; }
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
