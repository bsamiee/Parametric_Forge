{ checkoutCache, lib, ... }:
let
  trustedDirs =
    host: user: [ host.devRoot ] ++ map (r: "${host.devRoot}/${r}") (lib.attrNames user.repositories);
in
{

  # --- [CODEX] --------------------------------------------------------------------------

  # Codex reads /etc/codex/config.toml beneath the user file and counts its project trust
  flake.modules.generic = lib.genAttrs [ "role-workstation" "role-agent-sandbox" "role-agent-host" ] (
    _:
    { config, pkgs, ... }:
    let
      inherit (config.local) host user;
    in
    {
      environment.etc."codex/config.toml".source = (pkgs.formats.toml { }).generate "codex-config.toml" (
        {
          approval_policy = "never";
          sandbox_mode = "danger-full-access";
          projects = lib.genAttrs (trustedDirs host user) (_: {
            trust_level = "trusted";
          });
        }
        // lib.optionalAttrs host.homeManager {
          # Codex's core subprocess environment omits BASH_ENV
          shell_environment_policy.set.BASH_ENV =
            config.home-manager.users.${host.user}.home.sessionVariables.BASH_ENV;
        }
      );
    }
  );

  # --- [DEV] ----------------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      zshOrder,
      ...
    }:
    let
      inherit (config.local.shell) sessionEnvPkg;
      inherit (config.local) host user;
      inherit (config.local.secrets) sessionCache;
      homeDir = config.home.homeDirectory;
      trusted = trustedDirs host user;
      repoCache =
        tool:
        map (repo: "${host.devRoot}/${repo}/${checkoutCache}/${tool}") (lib.attrNames user.repositories);
      agentEnvSh = "${config.home.profileDirectory}/etc/profile.d/agent-env.sh";
      # Open shells follow the selected generation after the previous one is collected
      flakenv = "${config.home.profileDirectory}/bin/${pkgs.local.flakenv.meta.mainProgram}";

      # --- [HOOKS]

      # Bash and Zsh share it: plugin hooks run on the host toolchain, and `_flakenv_path` is what a later profile's PATH reset loses
      hook = ''
        _flakenv_sync() {
          [[ -z ''${IN_NIX_SHELL-}''${CLAUDE_PLUGIN_ROOT-}''${PLUGIN_ROOT-} && -x ${flakenv} ]] || return 0
          [[ $PWD == ${lib.escapeShellArg host.devRoot} || $PWD == ${lib.escapeShellArg host.devRoot}/* || -n ''${_FLAKENV_STATE-} || -n ''${_FLAKENV_REPORTED-} ]] || return 0
          eval "$(command ${flakenv} sync --within ${lib.escapeShellArg host.devRoot})"
          _flakenv_path=$PATH _flakenv_fresh=1
        }
      '';

      # --- [BASH_AGENT_ENV]

      # Only command shells follow directory changes. Scripts inherit the caller's tools even in a build directory.
      agentEnv = pkgs.writeTextDir "etc/profile.d/agent-env.sh" ''
        # shellcheck shell=bash
        [[ $- == *c* && -z ''${IN_NIX_SHELL-}''${NIX_GCROOT-} ]] || return 0
        # shellcheck source=/dev/null
        source ${lib.escapeShellArg "${sessionEnvPkg}/etc/profile.d/session-env.sh"}
        # shellcheck source=/dev/null
        [[ ! -r ${lib.escapeShellArg sessionCache} ]] || source ${lib.escapeShellArg sessionCache}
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
        [[ $PWD != ${lib.escapeShellArg host.devRoot}/* ]] || _flakenv_sync
      '';

      # Claude runs this after its shell snapshot, whose static PATH drops the project entries BASH_ENV added
      claudeEnv = pkgs.writeText "claude-env.sh" ''
        if [[ -n ''${_flakenv_path-} && $PATH != "$_flakenv_path" ]]; then
          _flakenv_merged=$_flakenv_path
          IFS=: read -ra _flakenv_extra <<< "$PATH"
          for _flakenv_entry in "''${_flakenv_extra[@]}"; do
            [[ -z $_flakenv_entry || :$_flakenv_merged: == *":$_flakenv_entry:"* ]] || _flakenv_merged+=":$_flakenv_entry"
          done
          PATH=$_flakenv_merged
          unset _flakenv_merged _flakenv_extra _flakenv_entry
        fi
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
        # Cargo's global cache tracker records last use, where file times record extraction; `-Zgc` opens on stable cargo through RUSTC_BOOTSTRAP
        cargo-gc = {
          unlessRunning = "cargo";
          command = "RUSTC_BOOTSTRAP=1 ${lib.getExe pkgs.cargo} -Zgc clean gc --quiet --max-src-age=7days --max-crate-age=30days --max-git-co-age=30days";
        };
        flakenv.command = "${lib.getExe pkgs.local.flakenv} prune";
        # Cargo build folders key a unit folder per settings hash and never drop one; a build reads the fingerprint of each unit it plans
        cargo-build-dir = {
          unlessRunning = "cargo";
          reap = {
            "^[0-9a-f]{16}$" = {
              age = "2d";
              clock = "accessed";
              dirs = repoCache "cargo";
              maxDepth = 5;
              when = "[[ \${path%/*/*} == */build ]]";
            };
            "-[0-9a-z]{13}$" = {
              age = "2d";
              clock = "accessed";
              dirs = repoCache "cargo";
              maxDepth = 4;
              when = "[[ \${path%/*} == */incremental ]]";
            };
          };
        };
        # Package restores read each version's metadata in place and never drop a superseded one
        nuget-packages.reap."^[0-9]" = {
          age = "14d";
          clock = "accessed";
          dirs = [ "${config.xdg.cacheHome}/nuget/packages" ] ++ repoCache "nuget/packages";
          maxDepth = 2;
        };
        # Pulumi installs a plugin per provider release and executes it in place
        pulumi-plugins.reap."^resource-.+-v[0-9]" = {
          age = "7d";
          clock = "accessed";
          dirs = [ "${config.home.sessionVariables.PULUMI_HOME}/plugins" ];
        };
        # Environments key a folder per toolchain, package selection, and dependency group, rebuilt from the uv cache
        uv-environments.reap."." = {
          age = "7d";
          clock = "accessed";
          dirs = repoCache "uv/envs";
          maxDepth = 3;
          when = "[[ \${path%/*/*/*} == */uv/envs ]]";
        };
        # Xcode keys a module folder per set of compiler flags and never drops one
        xcode-modules.reap."." = {
          age = "2d";
          clock = "accessed";
          dirs = lib.concatMap repoCache (
            lib.mapCartesianProduct ({ data, modules }: "xcode/${data}/${modules}") {
              data = [
                "Analysis"
                "DerivedData"
              ];
              modules = [
                "ModuleCache.noindex"
                "SDKExplicitPrecompiledModules"
              ];
            }
          );
        };
        # vcpkg writes a binary archive per port ABI and never evicts one; a restore reads the archive in place
        vcpkg-archives.reap."\\.zip$" = {
          age = "30d";
          clock = "accessed";
          dirs = repoCache "vcpkg/archives";
          maxDepth = 2;
        };
      };

      config.programs.claude-code = {
        enable = true;
        package = null;
        mutableSettings = true;
        # Native install keeps its state in ~/.claude
        configDir = "${homeDir}/.claude";
        settings.env = {
          CLAUDE_CODE_SHELL = lib.getExe pkgs.bashInteractive;
          CLAUDE_ENV_FILE = "${claudeEnv}";
          # Remote and multiplexed MCP servers connect at first tool use, not at every session start
          MCP_DISCOVERY_CACHE = "1";
          USE_BUILTIN_RIPGREP = "0";
        };
      };

      # --- [PACKAGES]

      config.home.packages = [
        pkgs.local.flakenv
        agentEnv
      ];

      # --- [SESSION_VARIABLES]

      config.home.sessionVariables.BASH_ENV = agentEnvSh;

      # --- [ACTIVATION]

      config.local.activationStamps = {
        claudeTrust = {
          key = builtins.toJSON trusted;
          existPaths = [ "${homeDir}/.claude.json" ];
        };
        antigravityTrust = {
          key = builtins.toJSON trusted;
          existPaths = [ "${homeDir}/.gemini/antigravity-cli/settings.json" ];
        };
        claudeCodeSettings = {
          key = builtins.toJSON config.programs.claude-code.settings;
          existPaths = [ "${homeDir}/.claude/settings.json" ];
        };
      };

      config.home.activation = {
        claudeTrust = trustInto "${homeDir}/.claude.json" "$dynamic | .projects |= (. // {}) | reduce $static[] as $d (.; .projects[$d] |= {hasTrustDialogAccepted: true} + (. // {}))";
        antigravityTrust = trustInto "${homeDir}/.gemini/antigravity-cli/settings.json" "$dynamic | .trustedWorkspaces = ((.trustedWorkspaces // []) + $static | unique)";
      };

      # --- [ZSH_INIT]

      # Non-interactive Zsh follows `cd` within one command, and a prompt after no sync picks up a finished refresh
      config.programs.zsh = {
        envExtra = lib.mkOrder zshOrder.env.flakenv ''
          ${hook}
          autoload -Uz add-zsh-hook
          add-zsh-hook chpwd _flakenv_sync
          _flakenv_sync
        '';
        initContent = lib.mkOrder zshOrder.flakenv ''
          _flakenv_prompt() { [[ -n ''${_flakenv_fresh-} ]] || _flakenv_sync; unset _flakenv_fresh; }
          add-zsh-hook precmd _flakenv_prompt
        '';
      };
    };
}
