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
        dotnetRoot = "${pkgs.local.dotnet-sdk}/share/dotnet";
        dotnetArch =
          pkgs.stdenv.hostPlatform.system
          |> pkgs.dotnetCorePackages.systemToDotnetRid
          |> lib.splitString "-"
          |> lib.last;
      in
      {

        # --- [ENVIRONMENT]

        environment.etc = lib.mkIf config.local.host.homeManager {
          "dotnet/install_location_${dotnetArch}".text = "${dotnetRoot}\n";
        };
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.dev =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config) xdg;
        dotnetSdk = pkgs.local.dotnet-sdk;
        cliHome = "${xdg.dataHome}/dotnet";
        pgrep =
          if pkgs.stdenv.hostPlatform.isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";

        # --- [NUGET]

        nugetCache = "${xdg.cacheHome}/nuget";
      in
      {

        # --- [DEFINITIONS]

        local.redeploy.cleaners = {
          roslyn = ''
            shopt -s nullglob
            ${pgrep} -x dotnet >/dev/null 2>&1 && exit 0
            compilers=(${dotnetSdk}/share/dotnet/sdk/*/Roslyn/bincore/VBCSCompiler.dll)
            (( ''${#compilers[@]} )) || exit 0
            TMPDIR=$(mktemp -d)
            export TMPDIR
            trap 'rm -rf -- "$TMPDIR"' EXIT
            DOTNET_EnableDiagnostics=0 ${lib.getExe dotnetSdk} "''${compilers[-1]}" "-purgecache:$(${lib.getExe' pkgs.coreutils "date"} -u +%FT%TZ)"
          '';
          workloads = ''
            ${pgrep} -x dotnet >/dev/null 2>&1 && exit 0
            [[ -d ${lib.escapeShellArg "${cliHome}/.dotnet/metadata/workloads"} ]] || exit 0
            TMPDIR=$(mktemp -d)
            export TMPDIR
            trap 'rm -rf -- "$TMPDIR"' EXIT
            DOTNET_EnableDiagnostics=0 DOTNET_CLI_HOME=${lib.escapeShellArg cliHome} ${lib.getExe dotnetSdk} workload clean >/dev/null
          '';
        };

        home.file."${cliHome}/.nuget/NuGet/config/machine.config".source =
          (pkgs.formats.xml { }).generate "machine.config"
            {
              configuration = {
                packageSources.add = {
                  "@key" = "dotnet${lib.versions.major dotnetSdk.version}";
                  "@value" = dotnetSdk.feed;
                };
                config.add = {
                  "@key" = "globalPackagesFolder";
                  "@value" = "${nugetCache}/packages";
                };
              };
            };

        # --- [PACKAGES]

        home.packages = [ dotnetSdk ];

        # --- [DOTNET]

        home.sessionVariables = {
          DOTNET_ROOT = "${dotnetSdk}/share/dotnet";
          DOTNET_CLI_TELEMETRY_OPTOUT = "1";
          DOTNET_GENERATE_ASPNET_CERTIFICATE = "false";
          DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = "false";
          DOTNET_CLI_USE_MSBUILD_SERVER = "0";
          DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = "true";
          DOTNET_NOLOGO = "1";
          DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK = "1";
          DOTNET_CLI_HOME = cliHome;
          NUGET_HTTP_CACHE_PATH = "${nugetCache}/http-cache";
          NUGET_PACKAGES = "${nugetCache}/packages";
          NUGET_PLUGINS_CACHE_PATH = "${nugetCache}/plugins-cache";
          NUGET_SCRATCH = "${nugetCache}/scratch";
        };
      };
  };
}
