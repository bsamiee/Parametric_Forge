{ pkgs, ... }: {
  programs.gallery-dl = {
    enable = true;
    package = pkgs.gallery-dl-current;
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
