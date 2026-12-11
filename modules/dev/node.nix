{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      osConfig,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [PATHS] ----------------------------------------------------------------------

      storeDir = "${config.xdg.dataHome}/pnpm/store";

      # --- [RUNTIME] --------------------------------------------------------------------

      node = pkgs.nodejs_latest;
      pnpm = pkgFor "pnpm";
      jsonFormat = pkgs.formats.json { };
      pnpmEnv = {
        PNPM_CONFIG_NPMRC_AUTH_FILE = "${config.xdg.configHome}/pnpm/nix-auth.ini";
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
        file = "${config.xdg.configHome}/configstore/cli-m365-config.json";
        create = true;
        patch = {
          disableTelemetry = true;
          printErrorsAsPlainText = false;
          prompt = false;
          showHelpOnFailure = false;
        };
      };

      local.maintenance.tasks = {
        npm = ''
          prune 14 ${lib.escapeShellArg osConfig.local.env.sharedEnv.npm_config_cache}
        '';
        pnpm = ''
          prune 14 ${lib.escapeShellArg "${config.xdg.cacheHome}/pnpm"}
          [[ ! -d ${lib.escapeShellArg storeDir} ]] || ${lib.getExe pnpm} store prune --reporter=silent || status=$?
        '';
        swc-native = ''
          prune 14 ${lib.escapeShellArg config.xdg.cacheHome}/swc-native-*
        '';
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
        NODE_REPL_HISTORY = "${config.xdg.stateHome}/node_repl_history";
        PNPM_CONFIG_GLOBAL_BIN_DIR = config.xdg.binHome;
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
