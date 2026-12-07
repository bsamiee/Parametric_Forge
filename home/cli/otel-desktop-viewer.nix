{
  launchdAgent,
  lib,
  pkgs,
  ...
}:
let
  unwrapped = lib.getExe pkgs.local.otel-desktop-viewer;
  wrapped = pkgs.writeShellApplication {
    name = "otel-desktop-viewer";
    text = ''
      case "''${1:-}" in
        services | traces | trace | span | logs | log | metrics | metric | attributes | query | export | import | settings)
          for arg in "''${@:2}"; do
            case "$arg" in
              --endpoint | --endpoint=* | -h | --help) exec ${lib.escapeShellArg unwrapped} "$@" ;;
            esac
          done
          subcmd="$1"
          shift
          exec ${lib.escapeShellArg unwrapped} "$subcmd" --endpoint http://localhost:4319 "$@"
          ;;
        *) exec ${lib.escapeShellArg unwrapped} "$@" ;;
      esac
    '';
  };
in
{
  home.packages = [ wrapped ];

  # --- [OTLP_RECEIVER]
  launchd.agents.otel-desktop-viewer = launchdAgent {
    name = "otel-desktop-viewer";
    argv = [
      unwrapped
      "--open-browser=false"
      "--browser-port"
      "4319"
    ];
    RunAtLoad = true;
    KeepAlive = true;
    waitForNixStore = false;
  };
}
