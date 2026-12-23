{
  config,
  inputs,
  lib,
  mkDerived,
  ...
}:
let
  inherit (config.local.colab) model;

  # --- [MODEL] --------------------------------------------------------------------------

  provider = "colab";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.colab.model = mkDerived lib.types.raw {
    id = "deepseek-v4.1-flash-1214";
    name = "DeepSeek V4.1 Flash 1214 · Abliterated · G4";
    spec = {
      variant = "VARIANT_GPU";
      accelerator = "G4";
      shape = "SHAPE_STANDARD";
    };
    window = 1048576;
    reply = 262144;
    reasoning = 393216;
    efforts = {
      minimal = null;
      medium = null;
      max = "max";
    };
    engine = {
      release = "b13494";
      cuda = {
        "12.8" = [
          "c772979a0a63b34178b93a1b073ac85d5fd0679f27d05b3a33c021dd42080908"
          "61188948e25ae88fb22334c82de41ef35598121f562ccccae15a93f0f92a5b4f"
        ];
        "13.5" = [
          "f614e7aa7bd2924fd92f0373f0c376432390e8efd5b4365fa7bd32c517310167"
          "24f9759b71a07a7e4b3a1f410a58f224202a06fddb6de5d69bed42dd1464fa52"
        ];
      };
    };
    repository = "heabsy/DeepSeek-V4.1-Flash-1214-Uncensored-GGUF";
    revision = "17865429d93c45f455aeac8f08ef6f19edc8d833";
    projector = "mmproj-DeepSeek-V4.1-Flash-1214-BF16.gguf";
    switches = [
      "-ngl"
      "99"
      "--fit"
      "off"
      "-ot"
      "blk\\.([0-9]|1[0-9]|2[0-7])\\.ffn_.*_exps\\.=CPU"
      "--cache-type-k"
      "f16"
      "--cache-type-v"
      "f16"
      "--lazy-mode"
      "on"
      "--no-repack"
      "--spec-type"
      "ngram-mod"
      "--image-max-tokens"
      "1024"
      "-ub"
      "512"
      "-b"
      "512"
      "--temp"
      "1.0"
      "--top-k"
      "0"
      "--top-p"
      "1.0"
      "--min-p"
      "0"
    ];
    files = [
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00001-of-00008.gguf"
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00004-of-00008.gguf"
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00005-of-00008.gguf"
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00006-of-00008.gguf"
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00007-of-00008.gguf"
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00008-of-00008.gguf"
    ];
    inMemory = [
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00002-of-00008.gguf"
      "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00003-of-00008.gguf"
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
