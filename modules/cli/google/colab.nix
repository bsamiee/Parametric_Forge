{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.local.google) slots;

  # --- [SLOTS] --------------------------------------------------------------------------

  ranks = lib.partition (name: slots.${name}.priority != null) (lib.attrNames slots);
  orderedSlots = lib.sortOn (name: slots.${name}.priority) ranks.right ++ ranks.wrong;
  colabSlots = lib.filter (name: slots.${name}.colab) orderedSlots;
  apiKeyVariables =
    slots
    |> lib.attrValues
    |> lib.catAttrs "geminiKeyEnv"
    |> lib.filter (variable: variable != null)
    |> lib.unique;

  # --- [MODELS] -------------------------------------------------------------------------

  provider = "colab";
  # The notebook holds the single model catalog so browser runs, Nix, the launcher and Pi read the same rows
  notebook = lib.importJSON ./Colab_Private_LLM.ipynb;
  servingCell = lib.findFirst (
    cell: cell.cell_type == "code" && (cell.id or null) == "chat"
  ) (throw "Colab_Private_LLM.ipynb must contain its chat cell") notebook.cells;
  programSource = lib.concatStrings servingCell.source;
  catalogParts = lib.splitString ''CATALOG = """'' programSource;
  models =
    if builtins.length catalogParts == 2 then
      builtins.fromJSON (lib.head (lib.splitString ''"""'' (lib.elemAt catalogParts 1)))
    else
      throw "Colab_Private_LLM.ipynb must define CATALOG";
  # Pi compacts while a full plain reply still fits
  compaction = lib.genAttrs' models (
    model:
    lib.nameValuePair "${provider}/${model.id}" {
      reserveTokens = model.reply;
      keepRecentTokens = model.window / 8;
    }
  );
in
{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let
      inherit (config.local.ssh) identityFile;
      inherit (pkgs.local.uv-tools) colabEnv;
      inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) pi;

      program = pkgs.writeText "colab-server.py" programSource;
      catalog = (pkgs.formats.json { }).generate "colab-models.json" models;
      python = lib.getExe' colabEnv "python";
      launcher = [
        ./colab.py
        (lib.concatStringsSep " " colabSlots)
        identityFile
      ];
      ssh = [ pkgs.openssh ];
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
                  catalog
                ]
              )
            } "$@"
          '';
        }
      );
      extension = pkgs.replaceVars ./pi.ts {
        inherit provider runtime;
        models = catalog;
      };
      tools = pkgs.runCommandLocal "colab-tools" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
        makeBinaryWrapper ${python} "$out/bin/colab" --prefix PATH : ${lib.makeBinPath ssh} \
          ${
            lib.concatMapStringsSep " " (arg: "--add-flag ${lib.escapeShellArg arg}") launcher
          } --add-flag cli
        makeBinaryWrapper ${lib.getExe pi} "$out/bin/pi-colab" \
          --unset AWS_ACCESS_KEY_ID --unset AWS_SECRET_ACCESS_KEY --unset AWS_PROFILE \
          --unset AWS_BEARER_TOKEN_BEDROCK \
          ${lib.concatMapStringsSep " " (name: "--unset ${lib.escapeShellArg name}") apiKeyVariables} \
          --add-flag --model --add-flag ${lib.escapeShellArg "${provider}/${(lib.head models).id}"} \
          --add-flag --models --add-flag ${lib.escapeShellArg "${provider}/*"}
      '';
    in
    {

      # --- [DEFINITIONS]

      local.directories."700" = [ "${config.xdg.stateHome}/colab" ];

      # --- [PACKAGES]

      home.packages = [ tools ];

      # --- [PI]

      programs.pi-coding-agent = {
        enable = true;
        package = lib.mkDefault null;
        mutableSettings = true;
        settings.compaction.modelOverrides = compaction;
        models.providers.${provider} = {
          name = "Colab";
          baseUrl = "http://127.0.0.1";
          api = "openai-completions";
          apiKey = "local";
          compat = {
            supportsReasoningEffort = false;
            thinkingFormat = "chat-template";
            chatTemplateKwargs = {
              enable_thinking."$var" = "thinking.enabled";
              reasoning_effort."$var" = "thinking.effort";
            };
          };
          models = map (model: {
            inherit (model) id name;
            reasoning = true;
            input = [
              "text"
              "image"
            ];
            contextWindow = model.window;
            maxTokens = model.reasoning;
            thinkingLevelMap = model.efforts;
          }) models;
        };
      };

      # --- [CONFIG_FILES]

      home.file."${config.programs.pi-coding-agent.configDir}/extensions/colab.ts".source = extension;
    };
}
