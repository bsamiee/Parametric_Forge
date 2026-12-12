{ mkEnvHook, mkRustToolchain, ... }:
{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.direnv =
    { lib, pkgs, ... }:
    {
      package = lib.mkDefault pkgs.direnv;
      unsetVar = [ "BASH_ENV" ];
      # direnv >= 2.38.2 honors DIRENV_EXE_PATH to re-exec this BASH_ENV-sanitized binary instead of scanning PATH
      env.DIRENV_EXE_PATH = "${placeholder "out"}/bin/direnv";
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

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
      inherit (config.local) host secrets user;

      # --- [DEV_ENVS]

      envHook = zshCompiled (
        pkgs.writeTextFile {
          name = "dev-envs";
          destination = "/init.zsh";
          text = mkEnvHook {
            inherit pkgs;
            inherit (host) devRoot;
            repositories = lib.attrNames user.repositories;
          };
        }
      );
      envHookFile = lib.escapeShellArg "${envHook}/init.zsh";

      # --- [CLAUDE_ENV_INIT]

      claudeEnvSnippet = pkgs.writeText "claude-env-snippet.sh" ''
        # __claude_env_init_loaded
        [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || source ${lib.escapeShellArg secrets.sessionCache}
        if [[ -f ${envHookFile} ]]; then
          source ${envHookFile}
          __env_leave
          __env_hook
        fi
        ${config.local.agentEnv}
      '';
      claudeEnvInit = pkgs.writeShellApplication {
        name = "claude-env-init";
        text = ''
          [[ -n ''${CLAUDE_ENV_FILE:-} ]] || exit 0
          [[ -f $CLAUDE_ENV_FILE && $(<"$CLAUDE_ENV_FILE") == *__claude_env_init_loaded* ]] && exit 0
          printf '%s\n' "$(<${claudeEnvSnippet})" >>"$CLAUDE_ENV_FILE"
        '';
      };
    in
    {

      # --- [OPTIONS]

      # Bash lines each Claude Code agent shell runs after the local.envs hook
      options.local.agentEnv = lib.mkOption {
        type = lib.types.lines;
        default = "";
      };

      # --- [DEFINITIONS]

      # cargo -Zgc is unstable, so it runs on the newest nightly in its minimal profile
      config.local.redeploy.cleaners.cargo-gc = {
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

      # --- [PACKAGES]

      config.home.packages = [ claudeEnvInit ];

      # --- [ZSH_INIT]

      # Every shell leaves the env it inherited and enters the one its directory resolves to
      config.programs.zsh = {
        envExtra = lib.mkOrder zshOrder.env.direnv ''
          source ${envHookFile}
          __env_leave
          __env_hook
        '';

        initContent = lib.mkOrder zshOrder.direnv ''
          autoload -Uz add-zsh-hook
          add-zsh-hook chpwd __env_hook
        '';
      };
    };
}
