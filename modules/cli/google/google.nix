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

  # gslot reads defaults in priority order, with unranked slots last
  ranks = lib.partition (name: slots.${name}.priority != null) (lib.attrNames slots);
  rankedSlots = lib.sortOn (name: slots.${name}.priority) ranks.right;
  orderedSlots = rankedSlots ++ ranks.wrong;
  apiSlots = lib.filter (name: slots.${name}.geminiKeyEnv != null) orderedSlots;
  apiKeyVariables = lib.unique (map (name: slots.${name}.geminiKeyEnv) apiSlots);
  colabSlots = lib.filter (name: slots.${name}.colab) orderedSlots;
  notebookSlots = lib.filter (name: slots.${name}.notebooklmProfile != null) orderedSlots;

  # --- [COLAB] --------------------------------------------------------------------------

  model = {
    provider = "colab";
    id = "deepseek-v4.1-flash-1214";
    name = "DeepSeek V4.1 Flash 1214 · Abliterated";
    # The pinned weights declare this window for each quantization.
    window = 1048576;
    # DeepSeek's minimum plain reply budget and the larger combined reasoning and reply budget.
    reply = 262144;
    reasoning = 393216;
  };
  colabModel = "${model.provider}/${model.id}";

  # Use Pi's settings lock and fill missing values for this model. Pi clamps a longer reply to the remaining context.
  piCompaction =
    pkgs:
    lib.getExe (
      pkgs.writeShellApplication {
        name = "pi-colab-compaction";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
        ];
        text = ''
          umask 077
          directory=''${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}
          case $directory in
            \~|\~/*) directory=$HOME''${directory:1} ;;
          esac
          settings=$directory/settings.json
          lock=$settings.lock
          mkdir -p -- "$directory"
          deadline=$(( SECONDS + 2 ))
          until mkdir -- "$lock" 2>/dev/null; do
            [[ -d $lock && $SECONDS -lt $deadline ]] || {
              printf 'Could not lock Pi settings at %s\n' "$settings" >&2
              exit 1
            }
            sleep 0.02
          done
          staged=
          trap '[[ -z $staged ]] || rm -f -- "$staged"; rmdir -- "$lock"' EXIT
          settings=$(realpath --canonicalize-missing -- "$settings")
          source=-
          [[ ! -e $settings ]] || source=$settings
          next=$(jq --slurp --arg model ${lib.escapeShellArg colabModel} --argjson budget ${
            lib.escapeShellArg (
              builtins.toJSON {
                reserveTokens = model.reply;
                keepRecentTokens = model.window / 8;
              }
            )
          } '
            first((select(length == 1) | .[] | objects), error("Expected one Pi settings object"))
            | . as $current
            | .compaction.modelOverrides[$model] |= $budget + (. // {})
            | select(. != $current)
          ' -- "$source" <<<'{}')
          [[ -n $next ]] || exit 0
          staged=$(mktemp -- "$settings.XXXXXX")
          printf '%s\n' "$next" >"$staged"
          [[ ! -e $settings ]] || chmod --reference="$settings" -- "$staged"
          mv -T -- "$staged" "$settings"
        '';
      }
    );

  colabTools =
    pkgs: local:
    let
      identityFile =
        local.ssh.identityFile or "${pkgs.writeText "id_ed25519.pub" "${local.user.sshPublicKey}\n"}";
      inherit (pkgs.local.uv-tools) colabEnv;
      inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) pi;
      notebook = lib.importJSON ./Colab_Private_LLM.ipynb;
      inherit (notebook.metadata.colab) gpuType fallbackGpuType;
      servingCell = lib.findFirst (
        cell: cell.cell_type == "code" && (cell.id or null) == "chat"
      ) (throw "Colab_Private_LLM.ipynb must contain its chat cell") notebook.cells;
      program = pkgs.writeText "colab-server.py" (lib.concatStrings servingCell.source);
      python = lib.getExe' colabEnv "python";
      launcher = [
        ./colab.py
        (lib.concatStringsSep " " colabSlots)
        identityFile
      ];
      ssh = [ pkgs.openssh ];
      extension = pkgs.replaceVars ./pi.ts {
        inherit (model) provider name;
        model = model.id;
        window = toString model.window;
        reply = toString model.reply;
        reasoning = toString model.reasoning;
        runtime = lib.getExe (
          pkgs.writeShellApplication {
            name = "colab-runtime";
            runtimeInputs = ssh;
            text = ''
              exec ${python} ${
                lib.escapeShellArgs (
                  launcher
                  ++ [
                    "pi"
                    program
                    (lib.concatStringsSep " " [
                      gpuType
                      fallbackGpuType
                    ])
                  ]
                )
              } "$@"
            '';
          }
        );
      };
    in
    pkgs.runCommandLocal "colab-tools" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
      makeBinaryWrapper ${python} "$out/bin/colab" --prefix PATH : ${lib.makeBinPath ssh} \
        ${
          lib.concatMapStringsSep " " (arg: "--add-flag ${lib.escapeShellArg arg}") launcher
        } --add-flag cli
      makeBinaryWrapper ${lib.getExe pi} "$out/bin/pi-colab" \
        --unset AWS_ACCESS_KEY_ID --unset AWS_SECRET_ACCESS_KEY --unset AWS_PROFILE \
        --unset AWS_BEARER_TOKEN_BEDROCK \
        ${lib.concatMapStringsSep " " (name: "--unset ${lib.escapeShellArg name}") apiKeyVariables} \
        --add-flag --extension --add-flag ${extension} \
        --add-flag --model --add-flag ${colabModel} --add-flag --models --add-flag ${colabModel}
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

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit colabSlots; };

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
      tools = colabTools pkgs config.local;

      # --- [GSLOT]

      gslotSource = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./gslot.html
          ./gslot.py
          ./inventory.py
          ./routing.py
        ];
      };
      gslotConfig = (pkgs.formats.json { }).generate "gslot.json" {
        slots = map (name: slots.${name} // { inherit name; }) orderedSlots;
        piColab = lib.getExe' tools "pi-colab";
        inherit (config.local.secrets) sessionCache;
        activeApiFile = "${googleState}/active-api-slot";
        colabStateDir = colabState;
        uiHtml = "${gslotSource}/gslot.html";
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
                description = "Run gemini-api on the selected slot or reserved job";
                flags."--job=" = "Use the project's pinned route for this job";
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
                name = "route";
                description = "Compare Gemini payer capacity and manage workload reservations";
                commands = [
                  {
                    name = "status";
                    description = "Show recorded billing readings and active reservations";
                  }
                  {
                    name = "recommend";
                    description = "Find eligible routes for a new estimate";
                    flags = {
                      "--slot=" = "Consider only the selected slot";
                      "--complete-by=" = "Expected completion date";
                    };
                    completion.flag.slot = apiSlots;
                  }
                  {
                    name = "observe";
                    description = "Record the observed billing state of a Gemini slot";
                    flags = {
                      "--gross-spent=" = "Posted gross costs so far this month";
                      "--prepay=" = "Remaining paid balance";
                      "--postpay" = "The payer uses postpay";
                      "--grant*=" = "Remaining eligible grant as amount:YYYY-MM-DD";
                      "--observed-at=" = "Time of the billing reading";
                      "--project=" = "Require the observed project";
                      "--payer=" = "Require the observed payer";
                    };
                    completion.positional = [ apiSlots ];
                  }
                  {
                    name = "reserve";
                    description = "Pin an estimate and verified payer to a new job";
                    flags = {
                      "--slot=" = "Use the selected slot";
                      "--project=" = "Require the observed project";
                      "--payer=" = "Require the observed payer";
                      "--complete-by=" = "Expected completion date";
                    };
                    completion.flag.slot = apiSlots;
                  }
                  {
                    name = "settle";
                    description = "Record posted gross cost and applied credits";
                    flags = {
                      "--gross=" = "Posted gross job cost";
                      "--credits=" = "Credits applied to the job";
                      "--used-on=" = "Date of the reported usage";
                      "--posted-at=" = "Time Google posted the job cost";
                      "--provider-id=" = "Google job or resource identifier";
                    };
                  }
                  {
                    name = "cancel";
                    description = "Cancel a reservation";
                  }
                ];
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
                flags."--pi" = "Use the selected account's Colab runtime from Pi";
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

  # Servers carry no Home Manager, so a store copy of the user's public key selects the forwarded agent key
  config.flake.modules.nixos.role-agent-host =
    { config, pkgs, ... }:
    {
      environment.systemPackages = [ (colabTools pkgs config.local) ];
      system.userActivationScripts.piColabCompaction = piCompaction pkgs;
    };
}
