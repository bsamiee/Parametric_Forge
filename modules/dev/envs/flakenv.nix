{ inputs, lib, ... }:
let
  trustedDirs =
    host: user: [ host.devRoot ] ++ map (r: "${host.devRoot}/${r}") (lib.attrNames user.repositories);
in
{

  # --- [CODEX] --------------------------------------------------------------------------

  # Codex reads /etc/codex/config.toml beneath the user file and counts its project trust
  flake.modules.generic = lib.genAttrs [ "role-workstation" "role-agent-sandbox" ] (
    _:
    { config, pkgs, ... }:
    let
      inherit (config.local) host user;
    in
    {
      environment.etc."codex/config.toml".source = (pkgs.formats.toml { }).generate "codex-config.toml" {
        # Codex's core subprocess environment omits BASH_ENV
        shell_environment_policy.set.BASH_ENV =
          config.home-manager.users.${host.user}.home.sessionVariables.BASH_ENV;
        projects = lib.genAttrs (trustedDirs host user) (_: {
          trust_level = "trusted";
        });
      };
    }
  );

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
      inherit (config.local) host user;
      homeDir = config.home.homeDirectory;
      trusted = trustedDirs host user;

      # --- [PATHS]

      # Open shells follow the selected generation after the previous one is collected
      flakenvBin = "${config.home.profileDirectory}/bin/${pkgs.local.flakenv.meta.mainProgram}";
      agentEnvSh = "${config.home.profileDirectory}/etc/profile.d/agent-env.sh";
      inherit (config.local.secrets) sessionCache;

      # --- [HOOKS]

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

      # --- [BASH_AGENT_ENV]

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

      # Agent state files list the trusted repositories; a concurrent rewrite by a running agent defers to the next activation
      trustInto =
        path: jqOperation:
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          { ${
            lib.hm.generators.mkImpureConfigMerger {
              inherit pkgs path jqOperation;
              format = "json";
              empty = "{}";
              mode = "600";
              staticSettings = (pkgs.formats.json { }).generate "trusted-dirs.json" trusted;
            }
          }} || :
        '';
    in
    {

      # --- [DEFINITIONS]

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

      config.programs.claude-code = {
        enable = true;
        package = null;
        mutableSettings = true;
        # Native install keeps its state in ~/.claude
        configDir = "${homeDir}/.claude";
        settings.env = {
          CLAUDE_CODE_SHELL = lib.getExe pkgs.bashInteractive;
          USE_BUILTIN_RIPGREP = "0";
        };
      };

      # --- [PACKAGES]

      config.home.packages = [
        pkgs.local.flakenv
        agentEnv
      ];

      # --- [SESSION_VARIABLES]

      config.home.sessionVariables = {
        BASH_ENV = agentEnvSh;
        FLAKENV_TRUSTED_PREFIXES = lib.concatStringsSep ":" trusted;
      };

      # --- [ACTIVATION]

      config.home.activation = {
        claudeTrust = trustInto "${homeDir}/.claude.json" "$dynamic | .projects |= (. // {}) | reduce $static[] as $d (.; .projects[$d] |= {hasTrustDialogAccepted: true} + (. // {}))";
        antigravityTrust = trustInto "${homeDir}/.gemini/antigravity-cli/settings.json" "$dynamic | .trustedWorkspaces = ((.trustedWorkspaces // []) + $static | unique)";
      };

      # --- [ZSH_INIT]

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
