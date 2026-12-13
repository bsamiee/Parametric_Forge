{

  # --- [CATALOG] ------------------------------------------------------------------------

  # The cask runs Parallels' installer, which owns the service and CLI links.
  local.applications.parallels = {
    id = "com.parallels.desktop.console";
    path = "/Applications/Parallels Desktop.app";
    cask = "parallels";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      home.packages = lib.optional (
        config.local.applications ? parallels && pkgs.stdenv.hostPlatform.isAarch64
      ) pkgs.local.pdfm-mcp;
    };
}
