{
  config,
  inputs,
  lib,
  mkDerived,
  site,
  ...
}:
let
  inherit (config.local) hosts manifest;
  inherit (config.local.colab) instance model;
  owner = hosts.${site.colab.host};

  # --- [MODEL] --------------------------------------------------------------------------

  provider = "colab";
  modelPin = "qwen4-35b-a3b";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.colab = {
    instance = mkDerived lib.types.raw {
      id = "pi_colab";
      driver = "pi";
      displayName = "Colab";
      config.binaryPath = "pi-colab";
    };
    model = mkDerived lib.types.raw {
      id = modelPin;
      name = "Qwen4 35B A3B · Abliterated";
      runtimeSpecs = [
        {
          variant = "VARIANT_GPU";
          accelerator = "L4";
          shape = "SHAPE_STANDARD";
        }
        {
          variant = "VARIANT_GPU";
          accelerator = "T4";
          shape = "SHAPE_HIGHMEM";
        }
      ];
      efforts = {
        off = "off";
        minimal = null;
        medium = null;
        xhigh = "xhigh";
      };
      engine = manifest.pins.llama-cpp;
      repository = manifest.sources.${modelPin}.repo;
      revision = manifest.pins.${modelPin}.version;
      quant = "UD-IQ4_XS";
      projector = manifest.sources.${modelPin}.file;
      switches = [
        "--load-mode"
        "mmap"
        "--lazy-mode"
        "on"
        "--kv-offload-dir"
        "/tmp"
        "-ctk"
        "q8_0"
        "-ctv"
        "q8_0"
      ];
    };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.dev =
    { config, pkgs, ... }:
    let
      inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) pi;
      socket = lib.head config.local.listeners.google;
      service =
        if config.local.host.name == owner.name then
          "http://${socket.address}:${toString socket.port}"
        else
          "https://${owner.fqdn}:${toString socket.port}";
      extension = pkgs.replaceVars ./pi.ts {
        inherit provider service;
      };
      launcher =
        pkgs.runCommandLocal instance.config.binaryPath { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            makeBinaryWrapper ${lib.getExe pi} "$out/bin/${instance.config.binaryPath}" \
              --unset AWS_ACCESS_KEY_ID --unset AWS_SECRET_ACCESS_KEY --unset AWS_PROFILE \
              --unset AWS_BEARER_TOKEN_BEDROCK \
              --unset OPENAI_API_KEY --unset ANTHROPIC_API_KEY \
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
        settings.httpIdleTimeoutMs = 0;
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
              input = [ "text" ] ++ lib.optional (model.projector != null) "image";
              thinkingLevelMap = model.efforts;
              samplingParams = {
                temperature = 1.0;
                top_k = 20;
                top_p = 0.95;
                min_p = 0.0;
                presence_penalty = 0.0;
                return_progress = true;
              };
              samplingParamsByThinkingLevel.off = {
                temperature = 0.7;
                top_p = 0.8;
                presence_penalty = 1.5;
              };
            }
          ];
        };
      };

      # --- [CONFIG_FILES]

      home.file."${config.programs.pi-coding-agent.configDir}/extensions/colab.ts".source = extension;
    };
}
