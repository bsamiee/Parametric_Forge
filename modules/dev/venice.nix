{
  config,
  inputs,
  lib,
  mkDerived,
  ...
}:
let
  inherit (config.local.venice) instance;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.venice.instance = mkDerived lib.types.raw {
    id = "pi_venice";
    driver = "pi";
    displayName = "Venice";
    config.binaryPath = "pi-venice";
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.dev =
    { config, pkgs, ... }:
    let
      inherit (inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}) pi;
      extension = "${./venice.ts}";
      launcher =
        pkgs.runCommandLocal instance.config.binaryPath { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            makeBinaryWrapper ${lib.getExe pi} "$out/bin/${instance.config.binaryPath}" \
              --unset AWS_ACCESS_KEY_ID --unset AWS_SECRET_ACCESS_KEY --unset AWS_PROFILE \
              --unset AWS_BEARER_TOKEN_BEDROCK \
              --unset OPENAI_API_KEY --unset ANTHROPIC_API_KEY \
              --unset GEMINI_API_KEY --unset GOOGLE_API_KEY \
              --add-flag --models --add-flag 'venice/*' \
              --add-flag --extension --add-flag ${extension}
          '';
    in
    {

      # --- [PACKAGES]

      home.packages = [ launcher ];

      # --- [CONFIG_FILES]

      home.file."${config.programs.pi-coding-agent.configDir}/extensions/venice.ts".source = extension;
    };
}
