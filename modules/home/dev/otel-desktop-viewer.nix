{ config, ... }:
let
  inherit (config.local.lib) mkUserService;
in
{
  flake.modules.homeManager.dev =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      # --- [WRAPPER] --------------------------------------------------------------------
      otelPort = 4319;
      otelUnwrapped = lib.getExe (pkgFor "otel-desktop-viewer");
      otelWrapped = pkgs.writeShellApplication {
        name = "otel-desktop-viewer";
        text = ''
          case "''${1:-}" in
            services | traces | trace | span | logs | log | metrics | metric | attributes | query | export | import | settings)
              for arg in "''${@:2}"; do
                case "$arg" in
                  --endpoint | --endpoint=* | -h | --help) exec ${lib.escapeShellArg otelUnwrapped} "$@" ;;
                esac
              done
              subcmd="$1"
              shift
              exec ${lib.escapeShellArg otelUnwrapped} "$subcmd" --endpoint http://localhost:${toString otelPort} "$@"
              ;;
            *) exec ${lib.escapeShellArg otelUnwrapped} "$@" ;;
          esac
        '';
      };
    in
    {
      # --- [SERVICE] --------------------------------------------------------------------
      imports = [
        (mkUserService {
          name = "otel-desktop-viewer";
          description = "OpenTelemetry desktop viewer and OTLP receiver";
          argv = [
            otelUnwrapped
            "--open-browser=false"
            "--browser-port"
            (toString otelPort)
          ];
        })
      ];

      home.packages = [ otelWrapped ];
    };
}
