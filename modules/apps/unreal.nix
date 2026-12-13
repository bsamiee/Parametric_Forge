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

      # --- [PATHS]

      support = "${config.home.homeDirectory}/Library/Application Support";

      # --- [UNREAL_ENGINE_CLI]

      engineBins =
        lib.genAttrs [
          "UnrealPak"
          "UnrealEditor-Cmd"
          "UnrealEditor-Mac-DebugGame-Cmd"
          "UnrealAtoS"
          "UnrealTraceServer"
          "UnrealObjectPtrTool"
          "zen"
        ] (name: "Binaries/Mac/${name}")
        // lib.genAttrs [ "RunUAT" "RunUBT" ] (name: "Build/BatchFiles/${name}.sh")
        // {
          UnrealInsights = "Binaries/Mac/UnrealInsights.app/Contents/MacOS/UnrealInsights";
        };
      engineDispatcher = pkgs.writeScriptBin "unreal-engine-cli" ''
        #!${lib.getExe (pythonFor pkgs)}
        from configparser import ConfigParser, Error as ConfigError
        from json import loads
        from os import X_OK, access, execv
        from pathlib import Path
        from re import fullmatch
        from sys import argv

        BINS = loads(${builtins.toJSON (builtins.toJSON engineBins)})
        LAUNCHER = Path(${builtins.toJSON "${support}/Epic/UnrealEngineLauncher/LauncherInstalled.dat"})
        REGISTRATIONS = Path(${builtins.toJSON "${support}/Epic/UnrealEngine/Install.ini"})

        # --- [OPERATIONS] ------------------------------------------------------------

        def project_at(directory: Path, /) -> Path | None:
            match tuple(directory.glob("*.uproject", case_sensitive=False)):
                case ():
                    return None
                case (project,):
                    return project
                case _:
                    raise ValueError(f"multiple project files in {directory}")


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
            cwd = Path.cwd()
            match explicit:
                case ():
                    return next((project for folder in (cwd, *cwd.parents) if (project := project_at(folder))), None)
                case (project, *others) if project.is_file() and all(project.samefile(other) for other in others):
                    return project
                case _:
                    raise ValueError("conflicting or invalid project arguments")


        def engine_root(folder: Path, /) -> bool:
            return (folder / "Engine/Binaries").is_dir() and (folder / "Engine/Build").is_dir()


        def registered_engine(association: str, /) -> Path | None:
            config = ConfigParser(interpolation=None, strict=False)
            config.read(REGISTRATIONS, encoding="utf-8-sig")
            value = next((
                config[section].get(association) for section in config.sections()
                if section.lower() == "installations"
            ), None)
            return Path(loads(value) if value.startswith('"') else value) if value else None


        def launcher_installations() -> dict[str, Path]:
            try:
                manifest = loads(LAUNCHER.read_text(encoding="utf-8-sig"))
            except FileNotFoundError:
                return {}
            return {
                name.removeprefix("UE_"): Path(row["InstallLocation"])
                for row in manifest["InstallationList"]
                if (name := row["AppName"]).startswith("UE_") and row["InstallLocation"]
            }


        def latest_engine(binary: str, /) -> Path | None:
            installations = (
                (tuple(map(int, version.groups())), location)
                for name, location in launcher_installations().items()
                if (version := fullmatch(r"(\d+)\.(\d+)", name))
                and engine_root(location)
                and (executable := location / "Engine" / binary).is_file()
                and access(executable, X_OK)
            )
            selected = max(installations, key=lambda entry: entry[0], default=None)
            return selected and selected[1]


        def associated_engine(project: Path, association: str, /) -> Path | None:
            return (
                project.parent / association if "/" in association
                else installed if (installed := launcher_installations().get(association)) is not None and engine_root(installed)
                else registered_engine(association)
            )


        def find_engine(binary: str, project: Path | None, /) -> Path | None:
            match project, project and loads(project.read_text(encoding="utf-8-sig")).get("EngineAssociation"):
                case None, _:
                    return latest_engine(binary)
                case Path(), str() as association if association:
                    return associated_engine(project, association.replace("\\", "/"))
                case Path(), _:
                    return next((folder for folder in project.parents if engine_root(folder)), None)


        # --- [COMPOSITION] -----------------------------------------------------------

        command = Path(argv[0]).name
        try:
            project = find_project(argv[1:])
            binary = BINS[command]
            engine = find_engine(binary, project)
            if engine is None or not engine_root(engine):
                raise ValueError(f"cannot resolve Unreal Engine installation ({engine or 'missing'})")
            executable = engine / "Engine" / binary
            execv(executable, [str(executable), *argv[1:]])
        except (ConfigError, OSError, ValueError, KeyError) as error:
            raise SystemExit(f"{command}: {error}") from None
      '';
    in
    {

      # --- [PACKAGES]

      home.packages = [
        (
          engineBins
          |> lib.mapAttrs' (
            name: _: lib.nameValuePair "bin/${name}" (lib.getExe' engineDispatcher "unreal-engine-cli")
          )
          |> pkgs.linkFarm "unreal-engine-cli-bins"
        )
      ];

      # --- [CONFIG_FILES]

      xdg.dataFile."unreal/python".source = unpackDebugpy "unreal-debugpy";

      # --- [ACTIVATION]

      local.initialFiles =
        let
          userConfig = {
            UserEngine."/Script/PythonScriptPlugin.PythonScriptPluginSettings"."+AdditionalPaths" =
              ''(Path="${config.xdg.dataHome}/unreal/python")'';
            UserEditorSettings = {
              "/Script/UnrealEd.CrashReportsPrivacySettings".bSendUnattendedBugReports = false;
              "/Script/UnrealEd.AnalyticsPrivacySettings".bSendUsageData = false;
            };
          };
        in
        lib.mapAttrs' (
          name: sections:
          lib.nameValuePair "unreal${name}" {
            target = "${support}/Epic/Unreal Engine/Engine/Config/${name}.ini";
            source = pkgs.writeText "${name}.ini" (lib.generators.toINI { } sections);
          }
        ) userConfig
        // {
          unrealBuildConfiguration = {
            target = "${config.xdg.configHome}/Unreal Engine/UnrealBuildTool/BuildConfiguration.xml";
            source = (pkgs.formats.xml { }).generate "BuildConfiguration.xml" {
              Configuration = {
                "@xmlns" = "https://www.unrealengine.com/BuildConfiguration";
                BuildConfiguration.bUseDSYMFiles = true;
              };
            };
          };
        };
    };
}
