{

  # --- [CATALOG] ------------------------------------------------------------------------

  # The cask runs Parallels' installer, which owns the service and CLI links.
  local.applications.parallels = {
    id = "com.parallels.desktop.console";
    path = "/Applications/Parallels Desktop.app";
    cask = "parallels";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.darwin = { pkgs, ... }: {
    home.packages = [ pkgs.local.pdfm-mcp ];
  };
}
