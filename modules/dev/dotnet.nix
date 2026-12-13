{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;

        # --- [DOTNET]

        withDotnet = host.homeManager;
        dotnetSdk = pkgs.local.dotnet-sdk;
        dotnetRoot = "${dotnetSdk}/share/dotnet";
        dotnetArch =
          pkgs.stdenv.hostPlatform.system
          |> pkgs.dotnetCorePackages.systemToDotnetRid
          |> lib.splitString "-"
          |> lib.last;
      in
      {

        # --- [OPTIONS]

        options.local.dotnet = {
          sdk = lib.mkOption {
            type = lib.types.package;
            default = dotnetSdk;
            defaultText = lib.literalMD "`pkgs.local.dotnet-sdk`";
            readOnly = true;
          };
          root = lib.mkOption {
            type = lib.types.str;
            default = dotnetRoot;
            defaultText = lib.literalMD "`\${pkgs.local.dotnet-sdk}/share/dotnet`";
            readOnly = true;
          };
        };

        # --- [ENVIRONMENT]

        config.environment = {
          variables = lib.mkIf withDotnet {
            DOTNET_ROOT = dotnetRoot;
            DOTNET_CLI_TELEMETRY_OPTOUT = "1";
            DOTNET_GENERATE_ASPNET_CERTIFICATE = "false";
            DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = "false";
          };
          etc."dotnet/install_location_${dotnetArch}" = lib.mkIf withDotnet {
            text = "${dotnetRoot}\n";
          };
        };
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.dev =
      {
        config,
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (config) xdg;
        inherit (config.local) cacheBase;
        dotnetSdk = osConfig.local.dotnet.sdk;

        # --- [NUGET]

        nugetCache = "${cacheBase}/nuget";
        nugetHttpCache = "${nugetCache}/http-cache";

        # --- [DOTNET_TOOLS]

        dotnetTools =
          manifest.tools.dotnet
          |> lib.filterAttrs (_: row: !(row.envOnly or false))
          |> lib.mapAttrsToList (name: _: pkgs.local.${name});
      in
      {

        # --- [DEFINITIONS]

        local.redeploy.cleaners.nuget = {
          tier = "deep";
          command = "DOTNET_EnableDiagnostics=0 NUGET_HTTP_CACHE_PATH=${lib.escapeShellArg nugetHttpCache} ${lib.getExe dotnetSdk} nuget locals http-cache --clear >/dev/null";
        };

        # --- [PACKAGES]

        home.packages = dotnetTools ++ [ dotnetSdk ];

        # --- [DOTNET]

        home.sessionVariables = {
          # The selected SDK and its baseline manifests come from the Nix package.
          DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = lib.mkDefault "true";
          DOTNET_NOLOGO = "1";
          DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK = "1";
          DOTNET_CLI_HOME = "${xdg.dataHome}/dotnet";
          NUGET_PACKAGES = "${nugetCache}/packages";
          NUGET_HTTP_CACHE_PATH = nugetHttpCache;
          NUGET_PLUGINS_CACHE_PATH = "${nugetCache}/plugins-cache";
          NUGET_SCRATCH = "${nugetCache}/scratch";
        }
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          # Reused MSBuild nodes can leave orphaned processes and sockets on macOS.
          MSBUILDDISABLENODEREUSE = lib.mkDefault "1";
        };
      };
  };
}
