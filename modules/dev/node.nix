{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config) xdg;
      inherit (config.local) cacheBase;

      # --- [PATHS] ----------------------------------------------------------------------

      storeDir = "${cacheBase}/pnpm/store";

      # --- [RUNTIME] --------------------------------------------------------------------

      node = pkgs.nodejs_latest;
      pnpm = pkgFor "pnpm";
      jsonFormat = pkgs.formats.json { };
      pnpmEnv = {
        PNPM_CONFIG_STORE_DIR = storeDir;
        PNPM_CONFIG_NPMRC_AUTH_FILE = "${xdg.configHome}/pnpm/nix-auth.ini";
        PNPM_CONFIG_UPDATE_NOTIFIER = "false";
      }
      // lib.optionalAttrs isDarwin {
        PNPM_CONFIG_MACOS_BACKUP_EXCLUDE_MODULES_DIR = "true";
        PNPM_CONFIG_MACOS_BACKUP_EXCLUDE_STORE_DIR = "true";
      };
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.jsonPatches.m365-config = {
        file = "${xdg.configHome}/configstore/cli-m365-config.json";
        create = true;
        patch = {
          disableTelemetry = true;
          printErrorsAsPlainText = false;
          prompt = false;
          showHelpOnFailure = false;
        };
      };

      local.redeploy.cleaners = {
        npm = {
          tier = "fast";
          prune."${cacheBase}/npm" = 14;
        };
        swc-native = {
          tier = "fast";
          command = ''
            shopt -s nullglob
            prune 14 ${lib.escapeShellArg xdg.cacheHome}/swc-native-*
          '';
        };
        pnpm = {
          tier = "deep";
          prune."${xdg.cacheHome}/pnpm" = 14;
          command = ''
            [[ ! -d ${lib.escapeShellArg storeDir} ]] || PNPM_CONFIG_STORE_DIR=${lib.escapeShellArg storeDir} ${lib.getExe pnpm} store prune --reporter=silent
          '';
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        node
        pnpm
        pkgs.local.chrome-devtools-mcp
        (if isDarwin then pkgs.local.npm-tools else pkgs.local.npm-tools.headless)
      ];

      # --- [NODE] -----------------------------------------------------------------------

      home.sessionVariables = pnpmEnv // {
        NODE_COMPILE_CACHE = "${cacheBase}/node";
        NODE_REPL_HISTORY = "${xdg.stateHome}/node_repl_history";
        PNPM_CONFIG_GLOBAL_BIN_DIR = xdg.binHome;
        npm_config_cache = "${cacheBase}/npm";
        npm_config_logs_dir = "${xdg.stateHome}/npm/logs";
        npm_config_userconfig = "${xdg.configHome}/npm/npmrc";
        npm_config_init_module = "${xdg.configHome}/npm/npm-init.js";
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile = {
        "pnpm/nix-auth.ini".text = "//registry.npmjs.org/:_authToken=\${NODE_AUTH_TOKEN?}\n";

        "cd4a/config.json".source = jsonFormat.generate "cd4a-config.json" {
          usageStatistics = false;
          performanceCrux = false;
        };
      };
    };
}
