{
  launchdAgent,
  lib,
  pkgs,
  ...
}:
{
  home.packages = [ pkgs.otel-desktop-viewer-current ];

  # --- [OTLP_RECEIVER]
  launchd.agents.otel-desktop-viewer = launchdAgent {
    name = "otel-desktop-viewer";
    argv = [
      (lib.getExe pkgs.otel-desktop-viewer-current)
      "--open-browser=false"
      "--browser-port"
      "4319"
    ];
    RunAtLoad = true;
    KeepAlive = true;
  };
}
