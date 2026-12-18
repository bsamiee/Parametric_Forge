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
      inherit (config) xdg;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      compileCache = "${xdg.cacheHome}/node";
      storeDir = "${xdg.cacheHome}/pnpm/store";
      pnpm = lib.getExe config.programs.pnpm.package;
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners = {
        node.prune.${compileCache} = 14;
        npm.prune.${config.programs.npm.settings.cache} = 14;
        swc-native.reap."^swc-native-" = {
          age = "14d";
          dirs = [ xdg.cacheHome ];
        };
        pnpm.command = "[[ ! -d ${lib.escapeShellArg storeDir} ]] || ${pnpm} --dir ${lib.escapeShellArg xdg.cacheHome} store prune --reporter=append-only";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        pkgs.local.cf
        pkgs.local.chrome-devtools-mcp
        pkgs.local.npm-tools-headless
      ]
      ++ lib.optionals isDarwin [
        pkgs.local.aio-cli
        pkgs.local.mermaid-cli
        pkgs.local.npm-tools-workstation
      ];

      # --- [NODE] -----------------------------------------------------------------------

      home.sessionVariables = {
        CF_SEND_TELEMETRY = "false";
        NODE_COMPILE_CACHE = compileCache;
        NODE_REPL_HISTORY = "${xdg.stateHome}/node_repl_history";
        PNPM_CONFIG_NPMRC_AUTH_FILE = "${xdg.configHome}/pnpm/nix-auth.ini";
        PNPM_CONFIG_UPDATE_NOTIFIER = "false";
      }
      // lib.optionalAttrs isDarwin {
        PNPM_CONFIG_MACOS_BACKUP_EXCLUDE_MODULES_DIR = "true";
        PNPM_CONFIG_MACOS_BACKUP_EXCLUDE_STORE_DIR = "true";
      };

      # --- [NPM] ------------------------------------------------------------------------

      programs.npm = {
        enable = true;
        package = pkgs.local.nodejs;
        settings = {
          cache = "${xdg.cacheHome}/npm";
          logs-dir = "${xdg.stateHome}/npm/logs";
          init-module = "${xdg.configHome}/npm/npm-init.js";
          update-notifier = false;
        };
      };

      # --- [PNPM] -----------------------------------------------------------------------

      programs.pnpm = {
        enable = true;
        package = pkgFor "pnpm";
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile = {
        "pnpm/nix-auth.ini".text = "//registry.npmjs.org/:_authToken=\${NODE_AUTH_TOKEN?}\n";
        "cd4a/config.json" = {
          text = builtins.toJSON {
            usageStatistics = false;
            performanceCrux = false;
          };
          force = true;
        };
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps.pnpmStore.existPaths = [ "${xdg.configHome}/pnpm/config.yaml" ];
      home.activation.pnpmStore = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run env XDG_CONFIG_HOME=${lib.escapeShellArg xdg.configHome} ${pnpm} \
          config set --location global store-dir ${lib.escapeShellArg storeDir}
      '';

      local.initialFiles.m365 = {
        target = "${xdg.configHome}/configstore/cli-m365-config.json";
        source = (pkgs.formats.json { }).generate "cli-m365-config.json" {
          disableTelemetry = true;
          printErrorsAsPlainText = false;
          prompt = false;
          showHelpOnFailure = false;
        };
      };
    };
}
