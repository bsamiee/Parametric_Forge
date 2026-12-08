{ mkUserService, ... }:
{
  flake.modules.homeManager.dev =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      otelUnwrapped = lib.getExe (pkgFor "otel-desktop-viewer");

      # --- [OTEL_DESKTOP_VIEWER] --------------------------------------------------------

      otelPort = 4319;
      otelWrapped = pkgs.writeShellApplication {
        name = "otel-desktop-viewer";
        text = ''
          case ''${1-} in
            services | traces | trace | span | logs | log | metrics | metric | attributes | query | export | import | settings)
              exec ${lib.escapeShellArg otelUnwrapped} "$1" --endpoint http://localhost:${toString otelPort} "''${@:2}"
              ;;
          esac
          exec ${lib.escapeShellArg otelUnwrapped} "$@"
        '';
      };
    in
    {

      # --- [USER_SERVICES] --------------------------------------------------------------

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

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ otelWrapped ];
    };
}
