{
  flake.modules.homeManager.media =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      # --- [MODELS] ---------------------------------------------------------------------
      modelRows = {
        "ggml-large-v3-turbo-q5_0.bin" = {
          base = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1";
          hash = "sha256-OUIhcJzVrR9AxG5gMcphvOiJMebgiMGIKUxtWlX/p+I=";
          flag = "-m";
        };
        "ggml-silero-v6.2.0.bin" = {
          base = "https://huggingface.co/ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b";
          hash = "sha256-KqJpt4XutTqCmDogUB3ffB2cSOM6tjpBORrGyff7aYc=";
          flag = "-vm";
        };
      };
      models = lib.mapAttrs (
        name: row:
        row
        // {
          file = pkgs.fetchurl {
            url = "${row.base}/${name}";
            inherit (row) hash;
          };
        }
      ) modelRows;
      whisperFlags =
        models
        |> lib.attrValues
        |> lib.filter (row: row ? flag)
        |> lib.concatMap (row: [
          "--add-flag"
          row.flag
          "--add-flag"
          "${row.file}"
        ])
        |> lib.escapeShellArgs;

      # --- [WRAPPER] --------------------------------------------------------------------
      whisperBase = pkgFor "whisper-cpp";
      whisperCpp = pkgs.symlinkJoin {
        inherit (whisperBase) pname version meta;
        paths = [ whisperBase ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/whisper-cli" ${whisperFlags}
        '';
      };
    in
    {
      home.packages = [ whisperCpp ];
      xdg.dataFile = lib.mapAttrs' (
        name: row: lib.nameValuePair "models/${name}" { source = row.file; }
      ) models;
    };
}
