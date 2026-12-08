{
  config,
  lib,
  mkEnvHook,
  mkRustToolchain,
  ...
}:
let
  inherit (config.local) envs;

  # --- [CARGO_GC] -----------------------------------------------------------------------

  # cargo -Zgc runs on the nightly a local.envs row pins, in its minimal profile
  channelOf =
    spec: if builtins.isPath spec then (lib.importTOML spec).toolchain.channel else spec.channel;
  nightly = lib.findFirst (lib.hasPrefix "nightly") null (
    lib.mapAttrsToList (_: row: channelOf row.rust) (lib.filterAttrs (_: row: row.rust != null) envs)
  );
in
{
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

      # --- [FORGE_ENVS] -----------------------------------------------------------------

      envHook = zshCompiled (
        pkgs.writeTextFile {
          name = "forge-envs";
          destination = "/init.zsh";
          text = mkEnvHook {
            inherit pkgs;
            inherit (host) devRoot;
            repositories = lib.attrNames user.repositories;
          };
        }
      );
      envHookFile = lib.escapeShellArg "${envHook}/init.zsh";

      # --- [CLAUDE_ENV_INIT] ------------------------------------------------------------

      claudeEnvSnippet = pkgs.writeText "claude-env-snippet.sh" ''
        # __claude_env_init_loaded
        [[ ! -f ${lib.escapeShellArg secrets.sessionCache} ]] || source ${lib.escapeShellArg secrets.sessionCache}
        if [[ -f ${envHookFile} ]]; then
          source ${envHookFile}
          __forge_env_leave
          __forge_env_hook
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

      # --- [OPTIONS] --------------------------------------------------------------------

      # Bash lines each Claude Code agent shell runs after the local.envs hook
      options.local.agentEnv = lib.mkOption {
        type = lib.types.lines;
        default = "";
      };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.maintenance.tasks.cargo-gc = lib.mkIf (nightly != null) {
        weekly = true;
        text = ''
          ${
            lib.getExe' (mkRustToolchain pkgs {
              channel = nightly;
              profile = "minimal";
            }) "cargo"
          } -Zgc clean gc --max-src-age="7 days" || status=$?
        '';
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [ claudeEnvInit ];

      # --- [ZSH_INIT] -------------------------------------------------------------------

      # Every shell leaves the env it inherited and enters the one its directory resolves to
      config.programs.zsh = {
        envExtra = lib.mkOrder zshOrder.env.envs ''
          source ${envHookFile}
          __forge_env_leave
          __forge_env_hook
        '';

        initContent = lib.mkOrder zshOrder.envs ''
          autoload -Uz add-zsh-hook
          add-zsh-hook chpwd __forge_env_hook
        '';
      };
    };
}
