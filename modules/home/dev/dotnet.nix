{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.dev =
    {
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (osConfig.local.env) dotnetSdk;

      # --- [DOTNET_TOOLS] ---------------------------------------------------------------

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

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks.nuget = {
        weekly = true;
        text = ''
          ${lib.getExe dotnetSdk} nuget locals http-cache --clear >/dev/null || status=$?
        '';
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = lib.mapAttrsToList mkDotnetTool manifest.tools.dotnet ++ [
        dotnetSdk
      ];

      # --- [DOTNET] ---------------------------------------------------------------------

      home.sessionVariables = {
        DOTNET_NOLOGO = "1";
        DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK = "1";
      };
    };
}
