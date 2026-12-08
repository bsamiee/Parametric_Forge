{
  flake.modules.homeManager.dev =
    { config, lib, ... }:
    {

      # --- [NIX_INIT] -------------------------------------------------------------------

      programs.nix-init = {
        enable = true;
        settings.access-tokens."github.com".command = [
          (lib.getExe config.programs.gh.package)
          "auth"
          "token"
        ];
      };
    };
}
