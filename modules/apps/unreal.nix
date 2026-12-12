{ pythonFor, ... }:
{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.epic = {
    id = "com.epicgames.EpicGamesLauncher";
    path = "/Applications/Epic Games Launcher.app";
    cask = "epic-games";
    spotlightExclude = [ "Library/Application Support/Epic" ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      unpackDebugpy,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      support = "${config.home.homeDirectory}/Library/Application Support";
      pythonModules = "${config.xdg.dataHome}/unreal/python";

      # --- [UNREAL_ENGINE_CLI] ----------------------------------------------------------

      engines = "${support}/Epic/UnrealEngineLauncher/LauncherInstalled.dat";
      registrations = "${support}/Epic/UnrealEngine/Install.ini";
      engineBins = {
        UnrealPak = "Binaries/Mac/UnrealPak";
        UnrealEditor-Cmd = "Binaries/Mac/UnrealEditor-Cmd";
        UnrealEditor-Mac-DebugGame-Cmd = "Binaries/Mac/UnrealEditor-Mac-DebugGame-Cmd";
        UnrealAtoS = "Binaries/Mac/UnrealAtoS";
        UnrealInsights = "Binaries/Mac/UnrealInsights.app/Contents/MacOS/UnrealInsights";
        UnrealTraceServer = "Binaries/Mac/UnrealTraceServer";
        UnrealObjectPtrTool = "Binaries/Mac/UnrealObjectPtrTool";
        zen = "Binaries/Mac/zen";
        RunUAT = "Build/BatchFiles/RunUAT.sh";
        RunUBT = "Build/BatchFiles/RunUBT.sh";
      };
      engineDispatcher = pkgs.writeTextFile {
        name = "unreal-engine-cli";
        destination = "/bin/unreal-engine-cli";
        executable = true;
        text = ''
          #!${lib.getExe (pythonFor pkgs)}
          from configparser import ConfigParser, Error as ConfigError
          from json import loads
          from os import execv
          from pathlib import Path
          from re import fullmatch
          from sys import argv

          BINS = loads(${builtins.toJSON (builtins.toJSON engineBins)})
          LAUNCHER = Path(${builtins.toJSON engines})
          REGISTRATIONS = Path(${builtins.toJSON registrations})

          # --- [OPERATIONS] ------------------------------------------------------------

          def project_at(directory: Path, /) -> Path | None:
              projects = tuple(directory.glob("*.uproject", case_sensitive=False))
              if len(projects) > 1:
                  raise ValueError(f"multiple project files in {directory}")
              return next(iter(projects), None)


          def find_project(arguments: list[str], /) -> Path | None:
              explicit = tuple(
                  Path(candidate).resolve(strict=True)
                  for argument in arguments
                  for candidate in (
                      argument.partition("=")[2] if argument.lower().startswith("-project=")
                      else "" if argument.startswith("-") else argument,
                  )
                  if Path(candidate).suffix.lower() == ".uproject"
              )
              if explicit:
                  project = explicit[0]
                  if not project.is_file() or not all(project.samefile(other) for other in explicit):
                      raise ValueError("conflicting or invalid project arguments")
                  return project
              cwd = Path.cwd()
              return next((project for folder in (cwd, *cwd.parents) if (project := project_at(folder))), None)


          def engine_root(folder: Path, /) -> bool:
              return (folder / "Engine/Binaries").is_dir() and (folder / "Engine/Build").is_dir()


          def registered_engine(association: str, /) -> str | None:
              config = ConfigParser(interpolation=None, strict=False)
              config.read(REGISTRATIONS, encoding="utf-8-sig")
              value = next((
                  config[section].get(association) for section in config.sections()
                  if section.lower() == "installations"
              ), None)
              return (loads(value) if value.startswith('"') else value) if value else None


          def launcher_installations() -> list[dict[str, str]]:
              return loads(LAUNCHER.read_text(encoding="utf-8-sig"))["InstallationList"] if LAUNCHER.is_file() else []


          def find_engine(project: Path | None, /) -> Path | None:
              if project is None:
                  match = max(
                      ((tuple(map(int, version.groups())), row["InstallLocation"])
                       for row in launcher_installations() if (version := fullmatch(r"UE_(\d+)\.(\d+)", row["AppName"]))),
                      default=None,
                  )
                  return Path(match[1]) if match else None
              association = loads(project.read_text(encoding="utf-8-sig")).get("EngineAssociation")
              if not isinstance(association, str) or not association:
                  return next((folder for folder in project.parents if engine_root(folder)), None)
              association = association.replace("\\", "/")
              if "/" in association:
                  return project.parent / association
              at = next((row["InstallLocation"] for row in launcher_installations() if row["AppName"] == f"UE_{association}"), None)
              return Path(location) if (location := at or registered_engine(association)) else None


          # --- [COMPOSITION] -----------------------------------------------------------

          command = Path(argv[0]).name
          try:
              project = find_project(argv[1:])
              engine = find_engine(project)
              if engine is None or not engine_root(engine):
                  raise ValueError(f"cannot resolve Unreal Engine installation ({engine or 'missing'})")
              executable = engine / "Engine" / BINS[command]
              execv(executable, [str(executable), *argv[1:]])
          except (ConfigError, OSError, ValueError, KeyError) as error:
              raise SystemExit(f"{command}: {error}") from None
        '';
      };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (
          engineBins
          |> lib.mapAttrs' (
            name: _: lib.nameValuePair "bin/${name}" (lib.getExe' engineDispatcher "unreal-engine-cli")
          )
          |> pkgs.linkFarm "unreal-engine-cli-bins"
        )
      ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.dataFile."unreal/python".source = unpackDebugpy "unreal-debugpy";

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.seedUnrealPreferences =
        let
          userConfig = {
            UserEngine."/Script/PythonScriptPlugin.PythonScriptPluginSettings"."+AdditionalPaths" =
              ''(Path="${pythonModules}")'';
            UserEditorSettings = {
              "/Script/UnrealEd.CrashReportsPrivacySettings".bSendUnattendedBugReports = false;
              "/Script/UnrealEd.AnalyticsPrivacySettings".bSendUsageData = false;
            };
          };
          defaults =
            lib.mapAttrs' (
              name: sections:
              lib.nameValuePair "${support}/Epic/Unreal Engine/Engine/Config/${name}.ini" (
                pkgs.writeText "${name}.ini" (lib.generators.toINI { } sections)
              )
            ) userConfig
            // {
              "${config.home.homeDirectory}/.config/Unreal Engine/UnrealBuildTool/BuildConfiguration.xml" =
                (pkgs.formats.xml { }).generate "BuildConfiguration.xml"
                  {
                    Configuration = {
                      "@xmlns" = "https://www.unrealengine.com/BuildConfiguration";
                      BuildConfiguration.bUseDSYMFiles = true;
                    };
                  };
            };
        in
        lib.hm.dag.entryAfter [ "linkGeneration" ] (
          lib.concatMapAttrsStringSep "\n" (
            path: source:
            let
              file = lib.escapeShellArg path;
            in
            ''
              if [[ ! -e ${file} && ! -L ${file} ]]; then
                run mkdir -p -- ${lib.escapeShellArg (dirOf path)}
                run ${lib.getExe' pkgs.coreutils "cp"} --update=none --no-preserve=mode -- ${source} ${file}
              fi
            ''
          ) defaults
        );
    };
}
