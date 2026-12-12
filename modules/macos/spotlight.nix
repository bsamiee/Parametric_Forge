{
  launchdJob,
  siteOptions,
  ...
}:
{
  flake.modules = {

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      {
        config,
        lib,
        pkgs,
        mkStampGate,
        ...
      }:
      let
        inherit (config.local) host user;
        inherit (config.local.site.network) reverseDns;
        inherit (host) homeDir devRoot logDir;
        siteApps = config.local.site.applications;
        devVolumeIsolated = config.local.darwin.volumes ? developer;

        # --- [EXCLUSIONS]

        volume = "/System/Volumes/Data";
        stateFile = "/var/db/spotlight-exclusions/state.json";
        appSupport = "${homeDir}/Library/Application Support";
        staticExclusions =
          map (path: "${homeDir}/${path}") [
            "Library/Caches"
            "Library/Caches/SwiftPM"
            "Library/CloudStorage"
            "Library/Mobile Documents"
            "Library/Application Support/FileProvider"
            "Library/Application Support/dotnet"
            "Library/Developer/Xcode/DerivedData"
            "Library/Developer/Xcode/Archives"
            "Library/Developer/Xcode/UserData/Previews"
            "Library/Developer/Xcode/iOS DeviceSupport"
            "Library/Developer/CoreSimulator"
            ".cache"
            ".local/state"
            ".local/share/cargo"
            ".local/share/rustup"
            ".local/share/nuget"
            ".local/share/uv"
            ".local/share/pnpm"
            ".local/share/npm"
            ".local/share/mise"
            ".cargo"
            ".rustup"
            ".nuget"
            ".npm"
            ".gemini"
            ".claude"
            ".codex"
            ".pixi"
          ]
          ++ [ logDir ]
          ++ lib.concatMap (a: map (p: "${homeDir}/${p}") (a.spotlightExclude or [ ])) (
            lib.attrValues siteApps
          );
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

        # --- [SPOTLIGHT_EXCLUSIONS]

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
                    ${
                      lib.concatStringsSep "|" (hiddenDirectories ++ generatedDirectories)
                    }) printf '%s/%s\0' "$repository" "$directory" ;;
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
            static="$scratch/static"
            dynamic="$scratch/dynamic"
            configuration="$scratch/volume.plist"
            scanErrors="$scratch/fd-errors"
            trap 'rm -rf -- "$scratch"' EXIT
            devRoot=${lib.escapeShellArg devRoot}
            if [[ ! -d $devRoot || ! -r $devRoot || ! -x $devRoot ]]; then
              printf 'spotlight-exclusions: development root unavailable: %s\n' "$devRoot" >&2
              exit 1
            fi
            {
              for directory in ${lib.escapeShellArgs (lib.unique config.local.spotlight.exclusions)}; do
                [[ ! -d $directory ]] || printf '%s\0' "$directory"
              done
            } >"$static"
            {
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
            } >"$dynamic"
            /usr/bin/mdutil -P ${lib.escapeShellArg volume} >"$configuration"
            mkdir -p ${lib.escapeShellArg (dirOf stateFile)}
            /usr/bin/osascript -l JavaScript ${./spotlight.js} "$static" "$dynamic" ${lib.escapeShellArg volume} ${lib.escapeShellArg stateFile} "$configuration"
          '';
        };
        staticCommand = pkgs.writeShellApplication {
          name = "spotlight-exclusions";
          runtimeInputs = [ pkgs.coreutils ];
          text = ''
            scratch=''${ mktemp -d; }
            static="$scratch/static"
            configuration="$scratch/volume.plist"
            trap 'rm -rf -- "$scratch"' EXIT
            {
              for directory in ${lib.escapeShellArgs (lib.unique config.local.spotlight.exclusions)}; do
                [[ ! -d $directory ]] || printf '%s\0' "$directory"
              done
            } >"$static"
            /usr/bin/mdutil -P ${lib.escapeShellArg volume} >"$configuration"
            mkdir -p ${lib.escapeShellArg (dirOf stateFile)}
            /usr/bin/osascript -l JavaScript ${./spotlight.js} "$static" /dev/null ${lib.escapeShellArg volume} ${lib.escapeShellArg stateFile} "$configuration"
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

        config.environment.systemPackages = [ (if devVolumeIsolated then staticCommand else command) ];

        # --- [ACTIVATION]

        config.system.activationScripts.postActivation.text = lib.mkIf devVolumeIsolated (
          lib.mkMerge [
            (mkStampGate {
              name = "spotlight-exclusions";
              key = lib.unique config.local.spotlight.exclusions;
              paths = [ (lib.escapeShellArg stateFile) ];
              order = {
                open = 1300;
                close = 1320;
              };
            })
            (lib.mkOrder 1310 "${lib.getExe staticCommand}")
          ]
        );

        # --- [LAUNCHD]

        config.launchd.daemons.spotlight-exclusions = lib.mkIf (!devVolumeIsolated) {
          command = lib.escapeShellArg (lib.getExe command);
          serviceConfig = launchdJob {
            name = "spotlight-exclusions";
            inherit reverseDns;
            logDir = "/var/log";
            lowPriority = true;
            extra = {
              RunAtLoad = true;
              WatchPaths = [
                devRoot
                "/Applications"
              ];
              ThrottleInterval = 300;
              StartCalendarInterval = {
                Hour = 4;
                Minute = 15;
              };
              Nice = 15;
            };
          };
        };
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.darwin =
      { config, lib, ... }:
      let
        tmExcludePaths = map (p: "${config.home.homeDirectory}/${p}") [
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

        # --- [ACTIVATION]

        local.activationStamps.tmExclusions.paths = map lib.escapeShellArg tmExcludePaths;
        home.activation.tmExclusions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          for _dir in ${lib.escapeShellArgs tmExcludePaths}; do
            if [[ -d $_dir ]] && ! /usr/bin/xattr -p com.apple.metadata:com_apple_backup_excludeItem "$_dir" >/dev/null 2>&1; then
              run /usr/bin/tmutil addexclusion "$_dir"
            fi
          done
        '';
      };
  };
}
