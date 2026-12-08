{ config, mkDotnetTool, ... }:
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

      home.packages =
        lib.mapAttrsToList (mkDotnetTool {
          inherit pkgs;
          sdk = dotnetSdk;
        }) (lib.filterAttrs (_: row: !row.envOnly or false) manifest.tools.dotnet)
        ++ [
          dotnetSdk
        ];

      # --- [DOTNET] ---------------------------------------------------------------------

      home.sessionVariables = {
        DOTNET_NOLOGO = "1";
        DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK = "1";
      };
    };
}
