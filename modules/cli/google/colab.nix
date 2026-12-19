{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (config.local.google) models port;

  # --- [MODELS] -------------------------------------------------------------------------

  provider = "colab";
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
      inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) pi;
      extension = pkgs.replaceVars ./pi.ts {
        inherit provider;
        models = (pkgs.formats.json { }).generate "colab-models.json" models;
        service = "http://127.0.0.1:${toString port}";
      };
      launcher = pkgs.runCommandLocal "pi-colab" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
        makeBinaryWrapper ${lib.getExe pi} "$out/bin/pi-colab" \
          --unset AWS_ACCESS_KEY_ID --unset AWS_SECRET_ACCESS_KEY --unset AWS_PROFILE \
          --unset AWS_BEARER_TOKEN_BEDROCK \
          --unset GEMINI_API_KEY --unset GOOGLE_API_KEY \
          --add-flag --model --add-flag ${lib.escapeShellArg "${provider}/${(lib.head models).id}"} \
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
