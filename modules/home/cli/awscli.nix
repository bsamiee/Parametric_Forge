{
  flake.modules.homeManager.base =
    { pkgFor, ... }:
    {

      # --- [AWSCLI] ---------------------------------------------------------------------

      programs.awscli = {
        enable = true;
        package = pkgFor "awscli2";
      };
    };
}
