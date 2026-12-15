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
      inherit (config.local) host user;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      compileCache = "${xdg.cacheHome}/node";
      storeDir = "${xdg.cacheHome}/pnpm/store";
      engineStore = "${config.programs.pnpm.pnpmHome}/package-manager-store";
      pnpm = lib.getExe config.programs.pnpm.package;
      flakenv = lib.getExe pkgs.local.flakenv;
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners = {
        # Node keys compile cache folders by release and binary and never evicts an entry
        node.prune.${compileCache} = 14;
        npm.prune.${config.programs.npm.settings.cache} = 14;
        swc-native.reap."^swc-native-" = {
          age = "14d";
          dirs = [ xdg.cacheHome ];
        };
        # pnpm's global config names the home store
        pnpm.command = "[[ ! -d ${lib.escapeShellArg storeDir} ]] || ${pnpm} --dir ${lib.escapeShellArg xdg.cacheHome} store prune --reporter=append-only";
        # Engines a version pin switches to register only their deleted install folders, so each prune drops every engine
        pnpm-engines.command = "[[ ! -d ${lib.escapeShellArg engineStore} ]] || ${pnpm} --dir ${lib.escapeShellArg xdg.cacheHome} store prune --store-dir ${lib.escapeShellArg engineStore} --reporter=append-only";
      }
      # A workspace naming its own store prunes it through the pnpm its environment pins, so a foreign release fetches no engine
      // lib.mapAttrs' (
        name: _:
        lib.nameValuePair "pnpm-${lib.toLower name}" {
          command = ''
            cd ${lib.escapeShellArg "${host.devRoot}/${name}"} 2>/dev/null && [[ -f pnpm-workspace.yaml ]] || exit 0
            store=''${ ${flakenv} exec -- pnpm store path;}
            [[ ''${store%/*} == ${lib.escapeShellArg storeDir} ]] || ${flakenv} exec -- pnpm store prune --reporter=append-only
          '';
        }
      ) user.repositories;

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
        # chrome-devtools-mcp reads its global config and never writes it; force replaces the earlier seeded copy
        "cd4a/config.json" = {
          text = builtins.toJSON {
            usageStatistics = false;
            performanceCrux = false;
          };
          force = true;
        };
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      # pnpm ranks its global config beneath each pnpm-workspace.yaml, which a PNPM_CONFIG_STORE_DIR variable would outrank
      local.activationStamps.pnpmStore.existPaths = [ "${xdg.configHome}/pnpm/config.yaml" ];
      home.activation.pnpmStore = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run env XDG_CONFIG_HOME=${lib.escapeShellArg xdg.configHome} ${pnpm} \
          config set --location global store-dir ${lib.escapeShellArg storeDir}
      '';

      # m365 cli config set rewrites its configstore file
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
