{
  launchdJob,
  siteOptions,
  ...
}:
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (config.local.site.network) reverseDns;
      inherit (host) homeDir devRoot logDir;

      # --- [EXCLUSIONS] -----------------------------------------------------------------

      volume = "/System/Volumes/Data";
      stateFile = "/var/db/spotlight-exclusions/state.json";
      appSupport = "${homeDir}/Library/Application Support";
      exclusions =
        map (path: "${homeDir}/${path}") [
          "Library/Caches"
          "Library/Developer/Xcode/DerivedData"
          "Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite"
        ]
        ++ map (path: "${appSupport}/${path}") [
          "Adobe/CEP/extensions"
          "Adobe/UXP"
          "Arc/User Data"
          "Blender"
          "Code - Insiders"
          "Epic"
          "FileProvider"
          "Google"
          "McNeel"
          "dotnet"
          "Spotify/PersistentCache"
          "Superhuman/Cache"
          "Superhuman/Code Cache"
          "Superhuman/Service Worker"
        ]
        ++ [ logDir ];
      hiddenDirectories = [
        ".artifacts"
        ".build"
        ".cache"
        ".devenv"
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
      ];
      generatedDirectories = [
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

      pruneFlags = lib.cli.toCommandLineShellGNU { } {
        exclude = map ciGlob (hiddenDirectories ++ generatedDirectories);
      };

      # --- [SPOTLIGHT_EXCLUSIONS] -------------------------------------------------------

      scanRepos = pkgs.writeShellApplication {
        name = "spotlight-scan-repos";
        runtimeInputs = [ pkgs.git ];
        text = ''
          shopt -s nocasematch
          while IFS= read -r -d "" repository; do
            repository=''${repository%/}
            repository=''${repository%/.git}
            git -c core.fsmonitor=false -C "$repository" ls-files --others --ignored --exclude-standard --directory -z |
              while IFS= read -r -d "" relative; do
                directory=''${relative%/}
                [[ $directory != "$relative" ]] || continue
                case "''${directory##*/}" in
                  ${lib.concatStringsSep "|" generatedDirectories}) printf '%s/%s\0' "$repository" "$directory" ;;
                esac
              done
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
          scratch=''${ mktemp -d; }
          desired="$scratch/desired"
          configuration="$scratch/volume.plist"
          scanErrors="$scratch/fd-errors"
          trap 'rm -rf -- "$scratch"' EXIT
          devRoot=${lib.escapeShellArg devRoot}
          if [[ ! -d $devRoot || ! -r $devRoot || ! -x $devRoot ]]; then
            printf 'spotlight-exclusions: development root unavailable: %s\n' "$devRoot" >&2
            exit 1
          fi
          {
            for directory in ${lib.escapeShellArgs exclusions}; do
              [[ ! -d $directory ]] || printf '%s\0' "$directory"
            done
            for directory in "$devRoot"/*/node_modules/; do
              [[ -L ''${directory%/} ]] || printf '%s\0' "''${directory%/}"
            done
            devDirs=("$devRoot"/*/)
            for repository in "''${devDirs[@]%/}"; do
              directory=${lib.escapeShellArg appSupport}/''${repository##*/}
              [[ ! -d $directory ]] || printf '%s\0' "$directory"
            done
            if (( ''${#devDirs[@]} )); then
              if ! fd --show-errors --hidden --no-ignore --prune --glob .git --type directory --type file --print0 \
                ${pruneFlags} \
                "''${devDirs[@]}" 2>"$scanErrors" \
                | /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe scanRepos} || [[ -s $scanErrors ]]; then
                cat "$scanErrors" >&2
                exit 1
              fi
            fi
          } >"$desired"
          /usr/bin/mdutil -P ${lib.escapeShellArg volume} >"$configuration"
          mkdir -p ${lib.escapeShellArg (dirOf stateFile)}
          /usr/bin/osascript -l JavaScript ${./spotlight.js} "$desired" ${lib.escapeShellArg volume} ${lib.escapeShellArg stateFile} "$configuration"
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [PACKAGES] -------------------------------------------------------------------

      environment.systemPackages = [ command ];

      # --- [LAUNCHD] --------------------------------------------------------------------

      launchd.daemons.spotlight-exclusions.serviceConfig = launchdJob {
        name = "spotlight-exclusions";
        inherit reverseDns;
        argv = [ (lib.getExe command) ];
        logDir = "/var/log";
        lowPriority = true;
        extra = {
          StartInterval = 21600;
          RunAtLoad = true;
        };
      };
    };
}
