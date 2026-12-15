"""Run an Unreal Engine tool from the engine the current project or the newest launcher install selects."""

from configparser import ConfigParser, Error as ConfigError
from json import loads
from os import access, execv, X_OK
from pathlib import Path
from re import fullmatch
import sys

# --- [OPERATIONS] -----------------------------------------------------------------------


def project_at(directory: Path, /) -> Path | None:
    """Return the single project file in a folder."""
    match tuple(directory.glob("*.uproject", case_sensitive=False)):
        case ():
            return None
        case (project,):
            return project
        case _:
            raise ValueError(f"multiple project files in {directory}")


def find_project(arguments: list[str], /) -> Path | None:
    """Return the project the arguments name, else the nearest one above the working folder."""
    explicit = tuple(
        Path(candidate).resolve(strict=True)
        for argument in arguments
        for candidate in (argument.partition("=")[2] if argument.lower().startswith("-project=") else "" if argument.startswith("-") else argument,)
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
    """Tell whether a folder holds an engine tree."""
    return (folder / "Engine/Binaries").is_dir() and (folder / "Engine/Build").is_dir()


def registered_engine(registrations: Path, association: str, /) -> Path | None:
    """Return the source build registered under an association identifier."""
    config = ConfigParser(interpolation=None, strict=False)
    config.read(registrations, encoding="utf-8-sig")
    value = next((config[section].get(association) for section in config.sections() if section.lower() == "installations"), None)
    match value:
        case None | "":
            return None
        case str():
            return Path(loads(value) if value.startswith('"') else value)


def launcher_installations(launcher: Path, /) -> dict[str, Path]:
    """Return launcher engine installs keyed by version."""
    try:
        manifest = loads(launcher.read_text(encoding="utf-8-sig"))
    except FileNotFoundError:
        return {}
    return {name.removeprefix("UE_"): Path(row["InstallLocation"]) for row in manifest["InstallationList"] if (name := row["AppName"]).startswith("UE_") and row["InstallLocation"]}


def latest_engine(launcher: Path, binary: Path, /) -> Path | None:
    """Return the newest launcher install holding an executable tool."""
    installations = (
        (tuple(map(int, version.groups())), location)
        for name, location in launcher_installations(launcher).items()
        if (version := fullmatch(r"(\d+)\.(\d+)", name)) and engine_root(location) and (executable := location / "Engine" / binary).is_file() and access(executable, X_OK)
    )
    selected = max(installations, default=None)
    return None if selected is None else selected[1]


def associated_engine(launcher: Path, registrations: Path, project: Path, association: str, /) -> Path | None:
    """Return the engine a project's association names."""
    return (
        project.parent / association
        if "/" in association
        else installed
        if (installed := launcher_installations(launcher).get(association)) is not None and engine_root(installed)
        else registered_engine(registrations, association)
    )


def find_engine(launcher: Path, registrations: Path, binary: Path, project: Path | None, /) -> Path | None:
    """Return the engine for a project, or the newest install outside one."""
    match project, project and loads(project.read_text(encoding="utf-8-sig")).get("EngineAssociation"):
        case None, _:
            return latest_engine(launcher, binary)
        case Path(), str() as association if association:
            return associated_engine(launcher, registrations, project, association.replace("\\", "/"))
        case Path(), _:
            return next((folder for folder in project.parents if engine_root(folder)), None)


def executable_for(config_file: Path, command: str, arguments: list[str], /) -> Path:
    """Return the tool executable a linked command name selects."""
    config = loads(config_file.read_text(encoding="utf-8"))
    binary = Path(config["bins"][command])
    engine = find_engine(Path(config["launcher"]), Path(config["registrations"]), binary, find_project(arguments))
    if engine is None or not engine_root(engine):
        raise ValueError(f"cannot resolve Unreal Engine installation ({engine or 'missing'})")
    return engine / "Engine" / binary


# --- [COMPOSITION] ----------------------------------------------------------------------

_, config_file, command, *arguments = sys.argv
try:
    executable = executable_for(Path(config_file), command, arguments)
    execv(executable, [str(executable), *arguments])  # ruff: ignore[start-process-with-no-shell]
except (ConfigError, OSError, ValueError, KeyError) as error:
    raise SystemExit(f"{command}: {error}") from None
