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

        withDotnet = !host.isVps;
        dotnetSdk = pkgs.dotnetCorePackages.combinePackages [
          pkgs.dotnetCorePackages.sdk_11_0-bin
          pkgs.dotnetCorePackages.sdk_10_0-bin
        ];
        dotnetRoot = "${dotnetSdk}/share/dotnet";
        dotnetArch =
          pkgs.stdenv.hostPlatform.system
          |> pkgs.dotnetCorePackages.systemToDotnetRid
          |> lib.splitString "-"
          |> lib.last;
      in
      {

        # --- [OPTIONS]

        options.local.env = {
          dotnetSdk = lib.mkOption {
            type = lib.types.package;
            default = dotnetSdk;
            readOnly = true;
          };
          dotnetRoot = lib.mkOption {
            type = lib.types.str;
            default = dotnetRoot;
            readOnly = true;
          };
        };

        # --- [DEFINITIONS]

        config.local.env.systemEnv = lib.optionalAttrs withDotnet {
          DOTNET_ROOT = dotnetRoot;
          DOTNET_CLI_TELEMETRY_OPTOUT = "1";
          DOTNET_GENERATE_ASPNET_CERTIFICATE = "false";
          DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = "false";
        };

        # --- [ENVIRONMENT]

        config.environment.etc."dotnet/install_location_${dotnetArch}" = lib.mkIf withDotnet {
          text = "${dotnetRoot}\n";
        };
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.dev =
      {
        lib,
        osConfig,
        pkgs,
        ...
      }:
      let
        inherit (osConfig.local.env) dotnetSdk;

        # --- [DOTNET_TOOLS]

        mkDotnetTool =
          package: row:
          (pkgs.buildDotnetGlobalTool {
            pname = builtins.head row.commands;
            inherit (row) version;
            nugetName = package;
            nugetHash = row.hash;
            executables = row.commands;
            dotnet-sdk = dotnetSdk;
            dotnet-runtime = dotnetSdk;
          }).overrideAttrs
            {
              useDotnetFromEnv = false;
            };
      in
      {

        # --- [DEFINITIONS]

        local.maintenance.tasks.nuget = ''
          ${lib.getExe dotnetSdk} nuget locals http-cache --clear >/dev/null || status=$?
        '';

        # --- [PACKAGES]

        home.packages = lib.mapAttrsToList mkDotnetTool manifest.tools.dotnet ++ [
          dotnetSdk
        ];

        # --- [DOTNET]

        home.sessionVariables = {
          DOTNET_NOLOGO = "1";
          DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK = "1";
        };
      };
  };
}
