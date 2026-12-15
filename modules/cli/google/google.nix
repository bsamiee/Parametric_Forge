{
  config,
  inputs,
  lib,
  pythonFor,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google) slots;

  # --- [ORDER] --------------------------------------------------------------------------

  # Ranked slots in priority order precede unranked ones, and gslot reads its defaults from this order
  ranks = lib.partition (name: slots.${name}.priority != null) (lib.attrNames slots);
  rankedSlots = lib.sortOn (name: slots.${name}.priority) ranks.right;
  orderedSlots = rankedSlots ++ ranks.wrong;
  apiSlots = lib.filter (name: slots.${name}.geminiKeyEnv != null) rankedSlots;
  colabSlots = lib.filter (name: slots.${name}.colab) orderedSlots;
  notebookSlots = lib.filter (name: slots.${name}.notebooklmProfile != null) orderedSlots;

  # --- [COLAB] --------------------------------------------------------------------------

  model = "deepseek-v4.1-flash-1214";
  # Every pinned GGUF size declares this window
  nativeWindow = 1048576;
  # DeepSeek's minimum output budget with reasoning off
  replyBudget = 262144;

  # Pi compacts while one full reply still fits the window and keeps the newest eighth verbatim, for this model alone
  piCompaction =
    pkgs:
    pkgs.writeShellScript "pi-colab-compaction" ''
      settings=''${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/settings.json
      mkdir -p "''${settings%/*}"
      current=$(cat "$settings" 2>/dev/null || printf '{}')
      next=$(${lib.getExe pkgs.jq} --argjson budget ${
        lib.escapeShellArg (
          builtins.toJSON {
            reserveTokens = replyBudget;
            keepRecentTokens = nativeWindow / 8;
          }
        )
      } '.compaction.modelOverrides["colab/${model}"] = $budget' <<<"$current")
      [[ $next == "$current" ]] || printf '%s\n' "$next" >"$settings"
    '';

  colabTools =
    pkgs: identityFile:
    let
      inherit (pkgs.local.uv-tools) colabEnv;
      inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) pi;
      notebook = lib.importJSON ./Colab_Private_LLM.ipynb;
      program = pkgs.writeText "colab.py" (
        notebook.cells
        |> lib.filter (cell: cell.cell_type == "code")
        |> lib.concatMapStringsSep "\n" (cell: lib.concatStrings cell.source)
      );
      python = lib.getExe' colabEnv "python";
      launcher = [
        ./colab.py
        (lib.concatStringsSep " " colabSlots)
        identityFile
      ];
      # Pi instantiates this only on an inference request. A fresh SSH identity keeps
      # both GUI-launched and remote turns independent of an interactive key agent
      extension = pkgs.replaceVars ./pi.ts {
        inherit model;
        window = toString nativeWindow;
        reply = toString replyBudget;
        runtime = pkgs.writeShellScript "colab-runtime" ''
          export PATH=${lib.makeBinPath [ pkgs.openssh ]}:$PATH
          exec ${python} ${lib.escapeShellArgs launcher} pi ${program} ${lib.escapeShellArg notebook.metadata.colab.gpuType} "$@"
        '';
      };
    in
    pkgs.runCommandLocal "colab-tools" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
      makeBinaryWrapper ${python} "$out/bin/colab" \
        ${
          lib.concatMapStringsSep " " (arg: "--add-flag ${lib.escapeShellArg arg}") launcher
        } --add-flag cli
      # Pi discovers unrelated Bedrock and Gemini models from the workstation environment.
      # Scope the dedicated picker without touching the user's normal Pi configuration.
      makeBinaryWrapper ${lib.getExe pi} "$out/bin/pi-colab" \
        --unset AWS_ACCESS_KEY_ID --unset AWS_SECRET_ACCESS_KEY --unset AWS_PROFILE \
        --unset AWS_BEARER_TOKEN_BEDROCK --unset GEMINI_API_KEY \
        --add-flag --extension --add-flag ${extension} --add-flag --model --add-flag colab/${model}
    '';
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

  config.local.secrets.refs =
    slots
    |> lib.attrValues
    |> lib.filter (slot: slot.geminiKeyEnv != null)
    |> map (slot: lib.nameValuePair slot.geminiKeyEnv { session = true; })
    |> lib.listToAttrs;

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
      tools = colabTools pkgs config.local.ssh.identityFile;

      # --- [GSLOT]

      gslotConfig = (pkgs.formats.json { }).generate "gslot.json" {
        slots = map (name: slots.${name} // { inherit name; }) orderedSlots;
        piColab = lib.getExe' tools "pi-colab";
        inherit (config.local.secrets) sessionCache;
        activeApiFile = "${googleState}/active-api-slot";
        colabStateDir = colabState;
        uiHtml = "${./gslot.html}";
        geminiApi = lib.getExe pkgs.local.gemini-api;
        colabCli = lib.getExe' tools "colab";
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
        pkgs.runCommandLocal "gslot"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "gslot";
          }
          (
            lib.concatMapAttrsStringSep "\n"
              (
                name: command:
                "makeBinaryWrapper ${
                  lib.getExe ((pythonFor pkgs).withPackages (p: [ p.msgspec ]))
                } \"$out/bin\"/${name} ${
                  lib.concatMapStringsSep " " (flag: "--add-flag ${lib.escapeShellArg flag}") (
                    [
                      "${./gslot.py}"
                      "${gslotConfig}"
                    ]
                    ++ command
                  )
                }"
              )
              {
                gslot = [ ];
                gemini-api = [ "api" ];
              }
          );
    in
    {

      # --- [DEFINITIONS]

      local.directories."700" = [
        colabState
        googleState
      ];

      # --- [PACKAGES]

      home.packages = [
        gslot
        tools
      ];
      home.activation.piColabCompaction = lib.hm.dag.entryAfter [
        "writeBoundary"
      ] "run ${piCompaction pkgs}";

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
                description = "Run gemini-api once on the selected slot";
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
                flags."--pi" = "Use Pi with a Colab runtime kept until 15 idle minutes";
                completion.positional = [ colabSlots ];
              }
              {
                name = "chat";
                description = "Open Gemini API chat, Cloud budgets and native notebook links";
                flags = {
                  "--report" = "Print current slot telemetry as JSON and exit";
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

  # Servers carry no Home Manager, so a store copy of the user's public key selects the forwarded agent key
  config.flake.modules.nixos.role-agent-host =
    { config, pkgs, ... }:
    {
      environment.systemPackages = [
        (colabTools pkgs "${pkgs.writeText "id_ed25519.pub" "${config.local.user.sshPublicKey}\n"}")
      ];
      system.userActivationScripts.piColabCompaction = "${piCompaction pkgs}";
    };
}
