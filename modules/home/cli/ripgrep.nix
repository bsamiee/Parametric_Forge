{
  flake.modules.homeManager.base = {

    # --- [RIPGREP] ----------------------------------------------------------------------

    programs.ripgrep = {
      enable = true;
      arguments = [
        "--hidden"
        "--glob=!.git"
      ];
    };
  };
}
