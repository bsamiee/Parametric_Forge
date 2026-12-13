{
  launchdJob,
  siteOptions,
  ...
}:
let

  # --- [EXCLUSIONS] ---------------------------------------------------------------------

  cachePaths = [
    "Library/Caches"
    ".cache"
    ".local/state"
    ".gemini"
    ".claude"
    ".codex"
    ".cargo"
    ".rustup"
    ".nuget"
    ".npm"
    ".local/share/pnpm"
    ".local/share/uv"
    "Library/Developer/CoreSimulator"
    "Library/Developer/Xcode/DerivedData"
    "Library/Developer/Xcode/Archives"
  ];
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [DARWIN]

    darwin.base =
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
        siteApps = config.local.site.applications;

        # --- [EXCLUSIONS]

        volume = "/System/Volumes/Data";
        stateFile = "/var/db/spotlight-exclusions/state.json";
        staticExclusions =
          map (path: "${homeDir}/${path}") (
            cachePaths
            ++ [
              "Library/CloudStorage"
              "Library/Mobile Documents"
              "Library/Application Support/FileProvider"
              "Library/Application Support/dotnet"
              "Library/Developer/Xcode/UserData/Previews"
              "Library/Developer/Xcode/iOS DeviceSupport"
              ".local/share/cargo"
              ".local/share/rustup"
              ".local/share/nuget"
              ".local/share/npm"
            ]
          )
          ++ [ logDir ]
          ++ lib.concatMap (a: map (p: "${homeDir}/${p}") (a.spotlightExclude or [ ])) (
            lib.attrValues siteApps
          );
        # Ignored artifact roots also contain design work. Limit exclusions to tool outputs.
        artifacts = ".artifacts";
        generatedArtifacts = [
          "cargo"
          "cmake"
          "dotnet"
          "javac"
          "swift"
          "tsc"
          "uv"
          "vite"
          "vitest"
        ];
        generatedDirectories = [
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
          exclude = map ciGlob ([ artifacts ] ++ generatedDirectories);
        };

        # --- [SPOTLIGHT_EXCLUSIONS]

        scanRepos = pkgs.writeShellApplication {
          name = "spotlight-scan-repos";
          runtimeInputs = [ pkgs.git ];
          text = ''
            shopt -s nocasematch
            while IFS= read -r -d "" repository; do
              repository=''${repository%/}
              repository=''${repository%/.git}
              git -c core.fsmonitor=false -C "$repository" ls-files --others --ignored --exclude-standard --directory -z </dev/null |
                while IFS= read -r -d "" relative; do
                  directory=''${relative%/}
                  [[ $directory != "$relative" ]] || continue
                  case "''${directory##*/}" in
                    ${artifacts}) printf '%s\0' "$repository/$directory"/{${lib.concatStringsSep "," generatedArtifacts}} ;;
                    ${lib.concatStringsSep "|" generatedDirectories}) printf '%s/%s\0' "$repository" "$directory" ;;
                  esac
                done
            done
          '';
        };
        spotlightCommand = pkgs.writeShellApplication {
          name = "spotlight-exclusions";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.fd
          ];
          text = ''
            state_dir=${lib.escapeShellArg (dirOf stateFile)}
            [[ -d $state_dir ]] || /usr/bin/install -d -m 0700 -o root -g wheel "$state_dir"
            [[ ! -L $state_dir ]]
            exec 9>>"$state_dir/lock"
            /usr/bin/lockf -t 30 9

            scratch=$(mktemp -d)
            static="$scratch/static"
            dynamic="$scratch/dynamic"
            configuration="$scratch/volume.plist"
            trap 'rm -rf -- "$scratch"' EXIT
            printf '%s\0' ${lib.escapeShellArgs (lib.unique config.local.spotlight.exclusions)} >"$static"

            volume=${lib.escapeShellArg volume}
            devRoot=${lib.escapeShellArg devRoot}
            volume_device=$(/usr/bin/stat -f %d "$volume")
            scan=unavailable
            {
              if [[ -d $devRoot && ! -L $devRoot && -r $devRoot && -x $devRoot ]]; then
                dev_device=$(/usr/bin/stat -f %d "$devRoot")
                if [[ $dev_device == "$volume_device" ]]; then
                  scanErrors="$scratch/fd-errors"
                  if fd --show-errors --hidden --no-ignore --one-file-system --prune --glob .git --type directory --type file --print0 \
                    ${pruneFlags} -- "$devRoot" 2>"$scanErrors" \
                    | /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe scanRepos} && [[ ! -s $scanErrors ]]; then
                    scan=complete
                  else
                    cat "$scanErrors" >&2
                    scan=failed
                  fi
                fi
              fi
            } >"$dynamic"

            /usr/bin/mdutil -P "$volume" >"$configuration"
            /usr/bin/osascript -l JavaScript ${./spotlight.js} "$static" "$dynamic" "$volume" ${lib.escapeShellArg stateFile} "$configuration" "$scan"
            [[ $scan != failed ]]
          '';
        };
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.spotlight.exclusions = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };

        # --- [DEFINITIONS]

        config.local.spotlight.exclusions = staticExclusions;

        # --- [PACKAGES]

        config.environment.systemPackages = [ spotlightCommand ];

        # --- [LAUNCHD]

        config.launchd.daemons.spotlight-exclusions = {
          command = lib.escapeShellArg (lib.getExe spotlightCommand);
          serviceConfig = launchdJob {
            name = "spotlight-exclusions";
            inherit reverseDns;
            logDir = "/var/log";
            lowPriority = true;
            extra = {
              RunAtLoad = true;
              WatchPaths = [
                devRoot
              ];
              ThrottleInterval = 300;
              StartInterval = 6 * 60 * 60;
              Nice = 15;
            };
          };
        };
      };

  };
}
