{ toolchainsFor, ... }:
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
      inherit ((toolchainsFor pkgs).node) settings;
      compileCache = "${xdg.cacheHome}/node-compile-cache";
      storeDir = "${xdg.cacheHome}/pnpm/store";
      pgrep = if isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners = {
        node = "${pgrep} -x node >/dev/null 2>&1 || rm -rf -- ${lib.escapeShellArg compileCache}";
        npm = "${pgrep} -x npm >/dev/null 2>&1 || rm -rf -- ${lib.escapeShellArg "${xdg.cacheHome}/npm"}";
        nx = ''
          shopt -s nullglob
          for dir in ${lib.escapeShellArg "${config.home.homeDirectory}/.nx"}/*; do
            [[ -d $dir/roots ]] || continue
            alive=0
            for root in "$dir"/roots/*; do
              [[ -f $root && -r $root ]] || continue
              [[ -d $(<"$root") ]] || { rm -f -- "$root"; continue; }
              alive=1
            done
            (( alive )) || rm -rf -- "$dir"
          done
        '';
        pnpm = "${pgrep} -x pnpm >/dev/null 2>&1 || [[ ! -d ${lib.escapeShellArg storeDir} ]] || ${
          lib.concatMapAttrsStringSep " " (name: value: "${name}=${lib.escapeShellArg value}") (
            settings // { PNPM_CONFIG_STORE_DIR = storeDir; }
          )
        } ${lib.getExe config.programs.pnpm.package} --dir ${lib.escapeShellArg xdg.cacheHome} store prune --reporter=append-only";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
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
        NODE_COMPILE_CACHE = compileCache;
        NODE_COMPILE_CACHE_PORTABLE = "1";
        NODE_REPL_HISTORY = "${xdg.stateHome}/node_repl_history";
        PNPM_CONFIG_NPMRC_AUTH_FILE = "${xdg.configHome}/pnpm/nix-auth.ini";
        PNPM_CONFIG_STORE_DIR = storeDir;
        PNPM_CONFIG_UPDATE_NOTIFIER = "false";
      }
      // settings
      // lib.optionalAttrs isDarwin {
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
