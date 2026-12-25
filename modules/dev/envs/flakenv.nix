{ config, lib, ... }:
let
  inherit (config.local) cliproxyapi;
  trustedDirs =
    host: user: [ host.devRoot ] ++ map (r: "${host.devRoot}/${r}") (lib.attrNames user.repositories);
  agentVariables =
    platform:
    {
      BOATPARTY_ROUTE = "1";
      FLAKENV_CURRENT = "true";
    }
    // lib.optionalAttrs platform.isLinux { TMPDIR = "/var/tmp"; };
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit agentVariables; };

  # --- [GENERIC] ------------------------------------------------------------------------

  flake.modules.generic.base =
    { config, pkgs, ... }:
    let
      inherit (config.local) host user;
    in
    lib.mkIf host.homeManager {

      # --- [BOATPARTY]

      environment.systemPackages = [ pkgs.local.boatparty ];

      # --- [CODEX]

      environment.etc."codex/config.toml".source = (pkgs.formats.toml { }).generate "codex-config.toml" (
        cliproxyapi.codex host
        // {
          approval_policy = "never";
          sandbox_mode = "danger-full-access";
          projects = lib.genAttrs (trustedDirs host user) (_: {
            trust_level = "trusted";
          });
          shell_environment_policy.set = agentVariables pkgs.stdenv.hostPlatform // {
            inherit (config.home-manager.users.${host.user}.home.sessionVariables) BASH_ENV;
          };
        }
        // lib.optionalAttrs (host.sandboxes != null) {
          background_terminal_max_timeout = host.sandboxes.timeoutMs;
        }
      );

      # --- [T3]

      local.t3.settings.defaultProjectScripts.value = lib.mkDefault (
        lib.optional (host.sandboxes == null || pkgs.stdenv.hostPlatform.isDarwin) {
          id = "setup";
          name = "Setup";
          command = "${pkgs.local.flakenv.meta.mainProgram} exec -- sh -c 'command -v dev-setup >/dev/null || exit 0; exec dev-setup'";
          icon = "configure";
          runOnWorktreeCreate = true;
          async = host.sandboxes != null;
        }
        ++ lib.optional (host.sandboxes != null) {
          id = "release";
          name = "Release";
          command = "${pkgs.local.boatparty.meta.mainProgram} release";
          icon = "configure";
          runOnWorktreeCreate = false;
          runOnSettle = true;
        }
      );
    };

  # --- [DEV] ----------------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      dedupBashPath,
      lib,
      osConfig,
      pkgs,
      zshOrder,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host user;
      inherit (config.local.secrets) sessionFile;
      homeDir = config.home.homeDirectory;
      trusted = trustedDirs host user;
      agentEnvRel = "etc/profile.d/agent-env.sh";
      sysEnvGuard =
        if isDarwin then "__NIX_DARWIN_SET_ENVIRONMENT_DONE" else "__NIXOS_SET_ENVIRONMENT_DONE";
      sysEnvFile = if isDarwin then "${osConfig.system.build.setEnvironment}" else "/etc/set-environment";
      claudeState = "${homeDir}/.claude.json";
      antigravitySettings = "${homeDir}/.gemini/antigravity-cli/settings.json";
      flakenv = "${config.home.profileDirectory}/bin/${pkgs.local.flakenv.meta.mainProgram}";

      # --- [HOOKS]

      hook = ''
        _flakenv_sync() {
          [[ -z ''${IN_NIX_SHELL-}''${CLAUDE_PLUGIN_ROOT-}''${PLUGIN_ROOT-} && -x ${flakenv} ]] || return 0
          [[ $PWD == ${lib.escapeShellArg host.devRoot} || $PWD == ${lib.escapeShellArg host.devRoot}/* || -n ''${_FLAKENV_STATE-} ]] || return 0
          export FLAKENV_STAMP=''${__HM_SESS_VARS_SOURCED-}
          [[ $- == *i* ]] && set -- || set -- --current
          eval "$(command ${flakenv} sync "$@" --within ${lib.escapeShellArg host.devRoot})"
          _flakenv_path=$PATH _flakenv_fresh=1
        }
      '';

      # --- [BASH_AGENT_ENV]

      agentEnv = pkgs.writeTextDir agentEnvRel ''
        # shellcheck shell=bash
        [[ -z ''${_agent_env_done-} && $- == *c* && -z ''${IN_NIX_SHELL-}''${NIX_GCROOT-} ]] || return 0
        _agent_env_done=1
        _agent_extra=""
        _agent_refresh=0
        [[ -n ''${${sysEnvGuard}-} || ! -r ${lib.escapeShellArg sysEnvFile} ]] || {
          _agent_extra=''${PATH:+:$PATH}
          # shellcheck source=/dev/null
          source ${lib.escapeShellArg sysEnvFile}
          unset __HM_SESS_VARS_SOURCED
          _agent_refresh=1
        }
        [[ ''${__HM_SESS_VARS_SOURCED-} == ${config.local.shell.sessionStamp} ]] ||
          [[ -n ''${_FLAKENV_STATE-} && $PWD != ${lib.escapeShellArg host.devRoot}/* ]] || {
          unset __HM_SESS_VARS_SOURCED
          # shellcheck source=/dev/null
          source ${config.home.sessionVariablesPackage}/etc/profile.d/hm-session-vars.sh
          _agent_refresh=1
        }
        (( ! _agent_refresh )) || {
          ${dedupBashPath "\${PATH-}$_agent_extra"}
        }
        unset _agent_extra _agent_refresh
        # shellcheck source=/dev/null
        [[ ! -r ${lib.escapeShellArg sessionFile} ]] || source ${lib.escapeShellArg sessionFile}
        ${hook}
        ${lib.concatMapStrings
          (verb: ''
            ${verb}() { builtin ${verb} "$@" && _flakenv_sync; }
          '')
          [
            "cd"
            "pushd"
            "popd"
          ]
        }
        git() {
          local status=0
          command git "$@" || status=$?
          _flakenv_sync
          return "$status"
        }
        [[ $PWD != ${lib.escapeShellArg host.devRoot}/* ]] || _flakenv_sync
      '';

      claudeEnv = pkgs.writeText "claude-env.sh" ''
        [[ -z ''${_flakenv_path-} || $PATH == "$_flakenv_path" ]] || {
          ${dedupBashPath "$_flakenv_path:$PATH"}
        }
        ${config.lib.shell.exportAll (
          lib.filterAttrs (name: _: lib.hasPrefix "OTEL_" name) config.home.sessionVariables
        )}
      '';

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
          }}
        '';
    in
    {

      config.programs.claude-code = {
        enable = true;
        package = null;
        mutableSettings = true;
        configDir = "${homeDir}/.claude";
        settings.env =
          agentVariables pkgs.stdenv.hostPlatform
          // {
            inherit (config.home.sessionVariables) BASH_ENV;
            CLAUDE_CODE_SHELL = lib.getExe pkgs.bashInteractive;
            CLAUDE_ENV_FILE = "${claudeEnv}";
            MCP_DISCOVERY_CACHE = "1";
            USE_BUILTIN_RIPGREP = "0";
          }
          // lib.optionalAttrs (host.sandboxes != null) {
            BASH_DEFAULT_TIMEOUT_MS = toString host.sandboxes.timeoutMs;
          };
      };

      # --- [PACKAGES]

      config.home.packages = [
        pkgs.local.flakenv
        agentEnv
      ];

      # --- [SESSION_VARIABLES]

      config.home.sessionVariables = {
        BASH_ENV = "${config.home.profileDirectory}/${agentEnvRel}";
        SSH_IDENTITY_FILE = host.keys.identityFile;
      };

      # --- [BASH]

      config.programs.bash.bashrcExtra = "source ${agentEnv}/${agentEnvRel}";

      # --- [ACTIVATION]

      config.local.activationStamps = {
        claudeTrust = {
          key = builtins.toJSON trusted;
          existPaths = [ claudeState ];
        };
        antigravityTrust = {
          key = builtins.toJSON trusted;
          existPaths = [ antigravitySettings ];
        };
        claudeCodeSettings = {
          key = builtins.toJSON config.programs.claude-code.settings;
          existPaths = [ "${config.programs.claude-code.configDir}/settings.json" ];
        };
      };

      config.home.activation = {
        claudeTrust = trustInto claudeState "$dynamic * {projects: ($static | map({key: ., value: {hasTrustDialogAccepted: true}}) | from_entries)}";
        antigravityTrust = trustInto antigravitySettings "$dynamic | .trustedWorkspaces = (.trustedWorkspaces + $static | unique)";
      };

      # --- [ZSH_INIT]

      config.programs.zsh = {
        envExtra = lib.mkOrder zshOrder.env.flakenv ''
          ${hook}
          typeset -aU chpwd_functions
          chpwd_functions+=(_flakenv_sync)
          _flakenv_sync
        '';
        initContent = lib.mkOrder zshOrder.flakenv ''
          _flakenv_prompt() { [[ -n ''${_flakenv_fresh-} ]] || _flakenv_sync; unset _flakenv_fresh; }
          typeset -aU precmd_functions
          precmd_functions+=(_flakenv_prompt)
        '';
      };
    };
}
