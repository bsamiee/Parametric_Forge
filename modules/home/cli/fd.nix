{
  flake.modules.homeManager.base = {

    # --- [FD] ---------------------------------------------------------------------------

    programs.fd = {
      enable = true;
      ignores = [ ".git/" ];
    };
  };
}
