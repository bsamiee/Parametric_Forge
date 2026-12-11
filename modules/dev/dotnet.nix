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

        options.local.env = {
          dotnetSdk = lib.mkOption {
            type = lib.types.package;
            default = dotnetSdk;
            defaultText = lib.literalMD "`pkgs.local.dotnet-sdk`";
            readOnly = true;
          };
          dotnetRoot = lib.mkOption {
            type = lib.types.str;
            default = dotnetRoot;
            defaultText = lib.literalMD "`\${pkgs.local.dotnet-sdk}/share/dotnet`";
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
        pkgs,
        ...
      }:
      let
        dotnetSdk = pkgs.local.dotnet-sdk;
        dotnetTools =
          manifest.tools.dotnet
          |> lib.filterAttrs (_: row: !(row.envOnly or false))
          |> lib.mapAttrsToList (_: row: pkgs.local.${builtins.head row.commands});
      in
      {

        # --- [DEFINITIONS]

        local.maintenance.tasks.nuget = ''
          ${lib.getExe dotnetSdk} nuget locals http-cache --clear >/dev/null || status=$?
        '';

        # --- [PACKAGES]

        home.packages = dotnetTools ++ [ dotnetSdk ];

        # --- [DOTNET]

        home.sessionVariables = {
          DOTNET_NOLOGO = "1";
          DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK = "1";
        };
      };
  };
}
