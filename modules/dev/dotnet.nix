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
        dotnetRoot = "${pkgs.local.dotnet-sdk}/share/dotnet";
        dotnetArch =
          pkgs.stdenv.hostPlatform.system
          |> pkgs.dotnetCorePackages.systemToDotnetRid
          |> lib.splitString "-"
          |> lib.last;
      in
      {

        # --- [ENVIRONMENT]

        environment = lib.mkIf config.local.host.homeManager {
          variables = {
            DOTNET_ROOT = dotnetRoot;
            DOTNET_CLI_TELEMETRY_OPTOUT = "1";
            DOTNET_GENERATE_ASPNET_CERTIFICATE = "false";
            DOTNET_ADD_GLOBAL_TOOLS_TO_PATH = "false";
          };
          etc."dotnet/install_location_${dotnetArch}".text = "${dotnetRoot}\n";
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

        # --- [NUGET]

        nugetCache = "${xdg.cacheHome}/nuget";
        nugetHttpCache = "${nugetCache}/http-cache";

        # --- [TESTING_PLATFORM]

        # dotnet test and Microsoft.Testing.Platform bind IPC sockets here, the cleaner reaps the hang dump server socket the test host never unlinks
        testingPipes = "${xdg.cacheHome}/dotnet/pipes";

        # --- [DOTNET_TOOLS]

        dotnetTools =
          manifest.tools.dotnet
          |> lib.filterAttrs (_: row: !(row.envOnly or false))
          |> lib.attrNames
          |> map (name: pkgs.local.${name});
      in
      {

        # --- [DEFINITIONS]

        local.redeploy.cleaners = {
          nuget.command = "[[ ! -d ${lib.escapeShellArg nugetHttpCache} ]] || DOTNET_EnableDiagnostics=0 NUGET_HTTP_CACHE_PATH=${lib.escapeShellArg nugetHttpCache} ${lib.getExe dotnetSdk} nuget locals http-cache --clear >/dev/null";
          # Workload updates leave superseded packs in the user-local install beside the read-only SDK
          workloads.command = "[[ ! -d ${lib.escapeShellArg "${cliHome}/.dotnet/metadata/workloads"} ]] || DOTNET_EnableDiagnostics=0 DOTNET_CLI_HOME=${lib.escapeShellArg cliHome} ${lib.getExe dotnetSdk} workload clean >/dev/null";
          testing-pipes.reap = {
            "." = {
              age = "1min";
              dirs = [ testingPipes ];
              when = "[[ -S $path && ! -v bound[$path] ]]";
            };
            # Folder one test run made for its sockets, once no process listens on any of them
            "^t-" = {
              age = "1min";
              dirs = [ testingPipes ];
              when = ''[[ -d $path && " ''${!bound[*]}" != *" $path/"* ]]'';
            };
          };
        };

        # NuGet merges additional user-wide configs beneath the NuGet.Config it writes and beneath each repository NuGet.config naming its own package folder
        home.file."${cliHome}/.nuget/NuGet/config/packages-folder.config".source =
          (pkgs.formats.xml { }).generate "packages-folder.config"
            {
              configuration.config.add = {
                "@key" = "globalPackagesFolder";
                "@value" = "${nugetCache}/packages";
              };
            };

        # --- [PACKAGES]

        home.packages = dotnetTools ++ [ dotnetSdk ];

        # --- [DOTNET]

        home.sessionVariables = {
          DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE = "true";
          DOTNET_NOLOGO = "1";
          DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK = "1";
          DOTNET_CLI_HOME = cliHome;
          NUGET_HTTP_CACHE_PATH = nugetHttpCache;
          NUGET_PLUGINS_CACHE_PATH = "${nugetCache}/plugins-cache";
          NUGET_SCRATCH = "${nugetCache}/scratch";
          TESTINGPLATFORM_PIPE_DIRECTORY = testingPipes;
        }
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          # MSBuild node reuse leaves orphaned processes and sockets on macOS
          MSBUILDDISABLENODEREUSE = "1";
          # Workers run as threads of one process in place of a process per core
          MSBUILDENABLEMULTITHREADED = "1";
        };
      };
  };
}
