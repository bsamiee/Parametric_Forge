{
  flake.modules.homeManager.media =
    {
      lib,
      pkgFor,
      pkgs,
      wrapPackage,
      ...
    }:
    let

      # --- [GGML_MODELS] ----------------------------------------------------------------

      models = lib.mapAttrs (_: pkgs.fetchurl) {
        m = {
          url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin";
          hash = "sha256-OUIhcJzVrR9AxG5gMcphvOiJMebgiMGIKUxtWlX/p+I=";
        };
        vm = {
          url = "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b/ggml-silero-v6.2.0.bin";
          hash = "sha256-KqJpt4XutTqCmDogUB3ffB2cSOM6tjpBORrGyff7aYc=";
        };
      };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (wrapPackage {
          package = pkgFor "whisper-cpp";
          args = [
            "--add-flags"
            (
              lib.concatMapAttrsStringSep " " (flag: model: "-${flag} ${model}") models + " --language auto --vad"
            )
          ];
        })
      ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.dataFile = lib.concatMapAttrs (_: model: { "whisper/${model.name}".source = model; }) models;
    };
}
