{ pkgs, ... }: {
  programs.gallery-dl = {
    enable = true;
    package = pkgs.local.gallery-dl;
    settings = {
      extractor = {
        cookies = [
          "chrome"
          "Default"
        ];
        postprocessors = [ { name = "metadata"; } ];
      };
      output.jsonl = true;
    };
  };
}
