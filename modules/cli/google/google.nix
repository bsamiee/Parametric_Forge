{
  config,
  lib,
  pythonFor,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google) slots;

  # --- [ORDER] --------------------------------------------------------------------------

  # gslot reads defaults in priority order, with unranked slots last
  ranks = lib.partition (name: slots.${name}.priority != null) (lib.attrNames slots);
  rankedSlots = lib.sortOn (name: slots.${name}.priority) ranks.right;
  orderedSlots = rankedSlots ++ ranks.wrong;
  apiSlots = lib.filter (name: slots.${name}.geminiKeyEnv != null) orderedSlots;
  apiKeyVariables = lib.unique (map (name: slots.${name}.geminiKeyEnv) apiSlots);
  colabSlots = lib.filter (name: slots.${name}.colab) orderedSlots;
  notebookSlots = lib.filter (name: slots.${name}.notebooklmProfile != null) orderedSlots;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.google = {
    slots = mkOption {
      type = types.attrsOf (
        types.submodule (
          { name, ... }:
          {
            options = {
              priority = mkOption {
                type = types.nullOr types.ints.positive;
                default = null;
              };
              geminiKeyEnv = mkOption {
                type = types.nullOr types.str;
                default = null;
              };
              gcloudConfig = mkOption {
                type = types.str;
                default = name;
              };
              gogAccount = mkOption {
                type = types.str;
                default = name;
              };
              colab = mkOption {
                type = types.bool;
                default = false;
              };
              notebooklmProfile = mkOption {
                type = types.nullOr types.str;
                default = null;
              };
            };
          }
        )
      );
      default = { };
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Symbolic slot names only; local gcloud, gog, 1Password session cache, and Colab ADC files hold emails, projects, and keys
  config.local.google = {
    slots = {
      personal = {
        priority = 1;
        geminiKeyEnv = "GEMINI_API_KEY";
        colab = true;
        notebooklmProfile = "default";
      };
      secondary = {
        priority = 2;
        geminiKeyEnv = "GEMINI_API_KEY_SECONDARY";
        gcloudConfig = "ultra-secondary";
        colab = true;
        notebooklmProfile = "secondary";
      };
      tertiary = {
        priority = 3;
        geminiKeyEnv = "GEMINI_API_KEY_TERTIARY";
        gcloudConfig = "ultra-tertiary";
        colab = true;
        notebooklmProfile = "tertiary";
      };
      work = { };
    };
  };

  config.local.secrets.refs = lib.genAttrs apiKeyVariables (_: {
    session = true;
  });

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications.gwscli.cask = "gwscli";

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;

      # --- [PATHS]

      colabState = "${config.xdg.stateHome}/colab";
      googleState = "${config.xdg.stateHome}/google";

      # --- [GSLOT]

      gslotSource = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./gslot.html
          ./gslot.py
          ./inventory.py
        ];
      };
      gslotConfig = (pkgs.formats.json { }).generate "gslot.json" {
        slots = map (name: slots.${name} // { inherit name; }) orderedSlots;
        piColab = "${config.home.profileDirectory}/bin/pi-colab";
        inherit (config.local.secrets) sessionCache;
        activeApiFile = "${googleState}/active-api-slot";
        colabStateDir = colabState;
        uiHtml = "${gslotSource}/gslot.html";
        geminiApi = lib.getExe pkgs.local.gemini-api;
        colabCli = "${config.home.profileDirectory}/bin/colab";
        colabScopes = [
          "openid"
          "https://www.googleapis.com/auth/cloud-platform"
          "https://www.googleapis.com/auth/userinfo.email"
          "https://www.googleapis.com/auth/colaboratory"
        ];
        theme = {
          inherit (theme) polarity;
          colors = theme.hexOf {
            bg = roles.surface.base;
            surface = roles.surface.raised;
            surface2 = roles.surface.overlay;
            border = roles.surface.selected;
            borderStrong = roles.focus.inactive;
            text = roles.text.primary;
            muted = roles.text.muted;
            accent = roles.accent.primary;
            accentFg = roles.text.inverse;
            green = roles.state.success;
            amber = roles.state.warning;
            red = roles.state.danger;
            blue = roles.state.info;
          };
          monoFont = lib.concatStringsSep ", " (
            map (family: ''"${family}"'') theme.fonts.chains.mono ++ [ "monospace" ]
          );
        };
      };
      gslot =
        let
          python = lib.getExe ((pythonFor pkgs).withPackages (p: [ p.msgspec ]));
          launcher = [
            "${gslotSource}/gslot.py"
            gslotConfig
          ];
        in
        pkgs.runCommandLocal "gslot"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "gslot";
          }
          (
            lib.concatMapAttrsStringSep "\n"
              (name: command: ''
                makeBinaryWrapper ${python} "$out/bin/${name}" ${
                  lib.concatMapStringsSep " " (arg: "--add-flag ${lib.escapeShellArg arg}") (launcher ++ command)
                }
              '')
              {
                gslot = [ ];
                gemini-api = [ "api" ];
              }
          );
    in
    {

      # --- [DEFINITIONS]

      local.directories."700" = [ googleState ];

      # --- [PACKAGES]

      home.packages = [ gslot ];

      # --- [COMPLETION]

      xdg.configFile."carapace/specs/gslot.yaml".source =
        (pkgs.formats.yaml { }).generate "carapace-gslot.yaml"
          {
            name = "gslot";
            description = "Run Google CLIs and cloud chat under unified account slots";
            commands = [
              {
                name = "exec";
                description = "Execute a command with slot-scoped Google environment variables";
                flags."--adc" = "Export the slot's isolated ADC as GOOGLE_APPLICATION_CREDENTIALS";
                completion.positional = [ orderedSlots ];
              }
              {
                name = "api";
                description = "Run gemini-api on the selected slot";
              }
              {
                name = "inventory";
                description = "List visible Cloud projects, deployed APIs, services and billing links";
                flags = {
                  "--json" = "Output JSON";
                  "--traffic" = "Include metered Cloud Monitoring traffic reads";
                };
                completion.positional = [ orderedSlots ];
              }
              {
                name = "notebook";
                description = "Show per-account NotebookLM usage, open a library or run a profile-scoped command";
                completion.positional = [ notebookSlots ];
                flags."--json" = "Report NotebookLM account and usage windows";
              }
              {
                name = "open";
                description = "List web services or open a service with its supported account selection";
              }
              {
                name = "colab";
                description = "Open the shared Colab notebook in the selected account";
                flags."--pi" = "Use a Colab runtime from Pi, on the best funded account unless one is named";
                completion.positional = [ colabSlots ];
              }
              {
                name = "chat";
                description = "Open Gemini chat and the Google dashboard";
                flags = {
                  "--report" = "Print current slot telemetry as JSON and exit";
                  "--include-colab" = "Read Colab compute-unit balances";
                  "--port=" = "Local loopback port";
                  "--no-open" = "Print URL without launching browser";
                };
              }
              {
                name = "use";
                description = "Set the active Gemini API slot for CLI and dashboard calls";
                completion.positional = [ apiSlots ];
              }
              {
                name = "status";
                description = "Show Google account slots, active API slot, and optional live Colab usage";
                flags = {
                  "--json" = "Output JSON";
                  "--live" = "Query live Colab compute-unit balances per slot";
                };
              }
              {
                name = "reset";
                description = "Reset the active Gemini API slot to the default";
              }
              {
                name = "colab-init";
                description = "Create an isolated Colab ADC for a slot without touching default gcloud ADC";
                completion.positional = [ colabSlots ];
              }
            ];
          };
    };

  config.flake.modules.homeManager.darwin =
    {
      config,
      lib,
      osConfig,
      ...
    }:
    let

      # --- [PATHS]

      gwscli = "${osConfig.homebrew.prefix}/bin/gwscli";
      gwscliClient = "${config.home.homeDirectory}/Library/Application Support/gwscli/client_credentials.json";
      gamClient = "${config.home.sessionVariables.GAMCFGDIR}/client_secrets.json";
    in
    {

      # --- [ENVIRONMENT]

      # Overrides the config.json switch `gwscli logging` writes
      home.sessionVariables.GWSCLI_TELEMETRY_ENABLED = "false";

      # --- [ACTIVATION]

      # Workspace sign-in uses GAM's desktop OAuth client. Setup asks before logging out, and with no client yet no session exists
      home.activation.seedGwscliClient = lib.hm.dag.entryAfter [ "injectSecretsFromVault" ] ''
        [[ -e ${lib.escapeShellArg gwscliClient} || ! -r ${lib.escapeShellArg gamClient} || ! -x ${lib.escapeShellArg gwscli} ]] ||
          run --quiet ${lib.escapeShellArg gwscli} auth setup --oauth_client_file=${lib.escapeShellArg gamClient} <<<Y
      '';
    };
}
