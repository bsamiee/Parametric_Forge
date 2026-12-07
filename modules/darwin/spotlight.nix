{ config, ... }:
let
  inherit (config.local.lib) launchdJob;
in
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # --- [SCOPE] ----------------------------------------------------------------------
      inherit (config.local) host user;
      inherit (host) homeDir devRoot;
      volume = "/System/Volumes/Data";
      appSupport = "${homeDir}/Library/Application Support";
      exclusions =
        map (path: "${homeDir}/${path}") [
          "Library/Caches"
          "Library/Logs"
          "Library/Developer/Xcode/DerivedData"
          "Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite"
        ]
        ++ map (path: "${appSupport}/${path}") [
          "Adobe/CEP/extensions"
          "Adobe/UXP"
          "Arc/User Data"
          "Blender"
          "Code"
          "Epic"
          "FileProvider"
          "Google"
          "McNeel"
          "dotnet"
          "Spotify/PersistentCache"
          "Superhuman/Cache"
          "Superhuman/Code Cache"
          "Superhuman/Service Worker"
        ];
      generatedDirectories = [
        ".artifacts"
        ".build"
        ".cache"
        ".direnv"
        ".gradle"
        ".mypy_cache"
        ".next"
        ".nuxt"
        ".nx"
        ".parcel-cache"
        ".pixi"
        ".pytest_cache"
        ".ruff_cache"
        ".svelte-kit"
        ".terraform"
        ".tmp"
        ".venv"
        "__pycache__"
        "bin"
        "binaries"
        "build"
        "cache"
        "deriveddata"
        "deriveddatacache"
        "dist"
        "intermediate"
        "node_modules"
        "obj"
        "out"
        "research"
        "target"
      ];
      ciGlob =
        name:
        name
        |> lib.stringToCharacters
        |> lib.concatMapStrings (
          ch:
          let
            lo = lib.toLower ch;
            hi = lib.toUpper ch;
          in
          if lo != hi then "[${lo}${hi}]" else ch
        );

      # --- [OPERATIONS] -----------------------------------------------------------------
      scanRepos = pkgs.writeShellApplication {
        name = "spotlight-scan-repos";
        runtimeInputs = [ pkgs.git ];
        text = ''
          shopt -s nocasematch
          while IFS= read -r -d "" repository; do
            repository=''${repository%/}
            repository=''${repository%/.git}
            while IFS= read -r -d "" relative; do
              directory=''${relative%/}
              [[ $directory != "$relative" ]] || continue
              case "''${directory##*/}" in
                ${lib.concatStringsSep "|" generatedDirectories}) printf '%s/%s\0' "$repository" "$directory" ;;
              esac
            done < <(git -c core.fsmonitor=false -C "$repository" ls-files --others --ignored --exclude-standard --directory -z)
          done
        '';
      };
      command = pkgs.writeShellApplication {
        name = "spotlight-exclusions";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.fd
        ];
        text = ''
          shopt -s nullglob
          stateDirectory=/var/db/spotlight-exclusions
          mkdir -p "$stateDirectory"
          state="$stateDirectory/state.json"
          work=''${ mktemp -d "$stateDirectory/spotlight.XXXXXX"; }
          finish() {
            local exitCode=$?
            (( exitCode != 0 )) || mv "$work/committed" "$state" || exitCode=$?
            rm -rf "$work"
            exit "$exitCode"
          }
          trap finish EXIT

          {
            for directory in ${lib.escapeShellArgs exclusions}; do
              [[ ! -d $directory ]] || printf '%s\0' "$directory"
            done
            for directory in ${lib.escapeShellArg homeDir}/.*/ ${lib.escapeShellArg devRoot}/*/{.*,node_modules}/; do
              [[ -L ''${directory%/} ]] || printf '%s\0' "$directory"
            done
            devDirs=(${lib.escapeShellArg devRoot}/*/)
            for repository in "''${devDirs[@]%/}"; do
              directory=${lib.escapeShellArg appSupport}/''${repository##*/}
              [[ ! -d $directory ]] || printf '%s\0' "$directory"
            done
            if (( ''${#devDirs[@]} )); then
              fd --hidden --no-ignore --prune --glob .git --type directory --type file --print0 \
                ${lib.cli.toCommandLineShellGNU { } { exclude = map ciGlob generatedDirectories; }} \
                "''${devDirs[@]}" \
                | /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe scanRepos}
            fi
          } >"$work/desired"
          /usr/bin/mdutil -P ${volume} >"$work/volume.plist"
          /usr/bin/osascript -l JavaScript ${./spotlight.js} "$work/desired" "$state" "$work/committed" "$work/volume.plist" ${volume}
        '';
      };
    in
    {
      # --- [COMPOSITION] ----------------------------------------------------------------
      environment.systemPackages = [ command ];

      launchd.daemons.spotlight-exclusions.serviceConfig = launchdJob {
        name = "spotlight-exclusions";
        argv = [ (lib.getExe command) ];
        logDir = "/var/log";
        lowPriority = true;
        extra.StartInterval = 21600;
      };
    };
}
