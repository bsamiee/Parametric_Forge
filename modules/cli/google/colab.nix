{
  config,
  inputs,
  lib,
  mkDerived,
  ...
}:
let
  inherit (config.local) manifest;
  inherit (config.local.colab) model;

  # --- [MODEL] --------------------------------------------------------------------------

  provider = "colab";
  modelPin = "deepseek-v4-1-flash-1214";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.colab.model = mkDerived lib.types.raw {
    id = "deepseek-v4.1-flash-1214";
    name = "DeepSeek V4.1 Flash 1214 · Abliterated";
    specs = [
      {
        variant = "VARIANT_GPU";
        accelerator = "G4";
        shape = "SHAPE_STANDARD";
      }
      {
        variant = "VARIANT_GPU";
        accelerator = "H100";
        shape = "SHAPE_STANDARD";
      }
      {
        variant = "VARIANT_GPU";
        accelerator = "A100";
        shape = "SHAPE_HIGHMEM";
      }
    ];
    window = 1048576;
    reply = 262144;
    reasoning = 393216;
    efforts = {
      minimal = null;
      medium = null;
      max = "max";
    };
    engine = manifest.pins.llama-cpp;
    repository = manifest.sources.${modelPin}.repo;
    revision = manifest.pins.${modelPin}.version;
    quant = "HC-Q3_K_M";
    projector = manifest.sources.${modelPin}.file;
    switches = [
      "--moe-cache-fit"
      "--no-repack"
      "--spec-type"
      "ngram-mod"
      "--image-max-tokens"
      "1024"
      "--temp"
      "1.0"
      "--top-k"
      "0"
      "--top-p"
      "1.0"
      "--min-p"
      "0"
    ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let
      inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) pi;
      socket = lib.head config.local.listeners.google;
      extension = pkgs.replaceVars ./pi.ts {
        inherit provider;
        model = (pkgs.formats.json { }).generate "colab-model.json" model;
        service = "http://${socket.address}:${toString socket.port}";
      };
      launcher = pkgs.runCommandLocal "pi-colab" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
        makeBinaryWrapper ${lib.getExe pi} "$out/bin/pi-colab" \
          --unset AWS_ACCESS_KEY_ID --unset AWS_SECRET_ACCESS_KEY --unset AWS_PROFILE \
          --unset AWS_BEARER_TOKEN_BEDROCK \
          --unset GEMINI_API_KEY --unset GOOGLE_API_KEY \
          --add-flag --model --add-flag ${lib.escapeShellArg "${provider}/${model.id}"} \
          --add-flag --models --add-flag ${lib.escapeShellArg "${provider}/*"}
      '';
    in
    {

      # --- [PACKAGES]

      home.packages = [ launcher ];

      # --- [PI]

      programs.pi-coding-agent = {
        enable = true;
        package = lib.mkDefault null;
        mutableSettings = true;
        settings = {
          httpIdleTimeoutMs = 0;
          compaction.modelOverrides."${provider}/${model.id}" = {
            reserveTokens = model.reply;
            keepRecentTokens = model.window / 8;
          };
        };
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
          models = [
            {
              inherit (model) id name;
              reasoning = true;
              input = [
                "text"
                "image"
              ];
              contextWindow = model.window;
              maxTokens = model.reasoning;
              thinkingLevelMap = model.efforts;
            }
          ];
        };
      };

      # --- [CONFIG_FILES]

      home.file."${config.programs.pi-coding-agent.configDir}/extensions/colab.ts".source = extension;
    };
}
