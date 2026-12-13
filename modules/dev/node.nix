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

      # --- [PATHS] ----------------------------------------------------------------------

      storeDir = "${xdg.cacheHome}/pnpm/store";
      cfState = lib.escapeShellArg "${xdg.configHome}/cloudflare/state.json";

      # --- [RUNTIME] --------------------------------------------------------------------

      pnpm = pkgFor "pnpm";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners = {
        npm = {
          tier = "fast";
          prune."${xdg.cacheHome}/npm" = 14;
        };
        swc-native = {
          tier = "fast";
          command = "prune 14 ${lib.escapeShellArg xdg.cacheHome}/swc-native-*";
        };
        pnpm = {
          tier = "deep";
          command = ''
            [[ ! -d ${lib.escapeShellArg storeDir} ]] || PNPM_CONFIG_STORE_DIR=${lib.escapeShellArg storeDir} \
              ${lib.getExe pnpm} --dir ${lib.escapeShellArg xdg.cacheHome} store prune --reporter=append-only
          '';
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        pkgs.nodejs_27
        pnpm
        pkgs.local.cf
        pkgs.local.chrome-devtools-mcp
        (if isDarwin then pkgs.local.npm-tools else pkgs.local.npm-tools.headless)
      ];

      # --- [NODE] -----------------------------------------------------------------------

      home.sessionVariables = {
        NODE_COMPILE_CACHE = "${xdg.cacheHome}/node";
        NODE_REPL_HISTORY = "${xdg.stateHome}/node_repl_history";
        PNPM_CONFIG_GLOBAL_BIN_DIR = xdg.binHome;
        PNPM_CONFIG_NPMRC_AUTH_FILE = "${xdg.configHome}/pnpm/nix-auth.ini";
        PNPM_CONFIG_STORE_DIR = storeDir;
        PNPM_CONFIG_UPDATE_NOTIFIER = "false";
        npm_config_cache = "${xdg.cacheHome}/npm";
        npm_config_logs_dir = "${xdg.stateHome}/npm/logs";
        npm_config_userconfig = "${xdg.configHome}/npm/npmrc";
        npm_config_init_module = "${xdg.configHome}/npm/npm-init.js";
      }
      // lib.optionalAttrs isDarwin {
        PNPM_CONFIG_MACOS_BACKUP_EXCLUDE_MODULES_DIR = "true";
        PNPM_CONFIG_MACOS_BACKUP_EXCLUDE_STORE_DIR = "true";
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."pnpm/nix-auth.ini".text = "//registry.npmjs.org/:_authToken=\${NODE_AUTH_TOKEN?}\n";

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps.seedCloudflareTelemetry.key = "cloudflare-initial-telemetry";

      # Preserve a saved choice and use the CLI's state writer for the initial preference.
      home.activation.seedCloudflareTelemetry = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        if [[ ! -L ${cfState} ]] && {
          [[ ! -e ${cfState} ]] || {
            [[ -f ${cfState} ]] &&
              ${lib.getExe pkgs.jq} -es 'length == 1 and (.[0] | type == "object" and .telemetry.preference? == null)' ${cfState} >/dev/null
          }
        }; then
          run env XDG_CONFIG_HOME=${lib.escapeShellArg xdg.configHome} CF_SEND_TELEMETRY=false \
            ${lib.getExe' pkgs.local.cf "cf"} --quiet cli telemetry disable
        fi
      '';

      local.initialFiles =
        let
          inherit (pkgs.formats.json { }) generate;
        in
        {
          cd4a = {
            target = "${xdg.configHome}/cd4a/config.json";
            source = generate "config.json" {
              usageStatistics = false;
              performanceCrux = false;
            };
          };
          m365 = {
            target = "${xdg.configHome}/configstore/cli-m365-config.json";
            source = generate "cli-m365-config.json" {
              disableTelemetry = true;
              printErrorsAsPlainText = false;
              prompt = false;
              showHelpOnFailure = false;
            };
          };
        };
    };
}
