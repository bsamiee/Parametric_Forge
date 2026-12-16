{ siteOptions, ... }:
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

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
      inherit (host) homeDir devRoot;
      inherit (config.home-manager.users.${user.username}) xdg home;
      siteApps = config.local.site.applications;

      # --- [EXCLUSIONS]

      volume = "/System/Volumes/Data";
      stateFile = "/var/db/spotlight-exclusions/state.json";
      # Cloud drives stay indexed, as File Provider items are found only through their own paths; tool homes hold packages and registries
      staticExclusions = [
        host.logDir
        xdg.cacheHome
        xdg.stateHome
        "${xdg.dataHome}/uv"
      ]
      ++ lib.attrValues (
        builtins.intersectAttrs {
          CARGO_HOME = null;
          DOTNET_CLI_HOME = null;
          PNPM_HOME = null;
        } home.sessionVariables
      )
      ++ map (path: "${homeDir}/${path}") (
        [
          "Library/Caches"
          "Library/Application Support/FileProvider"
          "Library/Application Support/dotnet"
          "Library/Developer/CoreSimulator"
          "Library/Developer/Xcode/DerivedData"
          "Library/Developer/Xcode/UserData/Previews"
          ".gemini"
          ".claude"
          ".codex"
        ]
        ++ lib.concatMap (app: app.spotlightExclude) (lib.attrValues siteApps)
      );
      # Ignored artifact roots also hold design work, so exclusions cover their tool outputs alone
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
        lib.concatMapStrings (ch: "[${lib.toLower ch}${lib.toUpper ch}]") (lib.stringToCharacters name);
      pruneFlags = lib.cli.toCommandLineShellGNU { } {
        exclude = map ciGlob ([ artifacts ] ++ generatedDirectories);
      };

      # --- [SPOTLIGHT_EXCLUSIONS]

      spotlightPolicy = pkgs.writeText "spotlight-exclusions.plist" (
        lib.generators.toPlist { escape = true; } {
          inherit volume stateFile;
          paths = lib.unique staticExclusions;
        }
      );
      scanRepo = pkgs.writeShellApplication {
        name = "spotlight-scan-repo";
        runtimeInputs = [ pkgs.git ];
        text = ''
          shopt -s extglob nocasematch lastpipe
          repository=''${1%/}
          repository=''${repository%/.git}
          emit() {
            local relative=$2
            case $relative in
              ?(*/)${artifacts}/) printf '%s\0' "$repository/$relative"{${lib.concatStringsSep "," generatedArtifacts}} ;;
              ?(*/)@(${lib.concatStringsSep "|" generatedDirectories})/) printf '%s\0' "$repository/''${relative%/}" ;;
            esac
          }
          git -C "$repository" ls-files --others --ignored --exclude-standard --directory -z </dev/null |
            mapfile -d "" -C emit -c 1
        '';
      };
      # launchd runs one instance of the job at a time, and `launchctl kickstart` starts it on demand
      spotlightCommand = pkgs.writeShellApplication {
        name = "spotlight-exclusions";
        text = ''
          shopt -s inherit_errexit
          enable mktemp rm
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
          state_dir=${lib.escapeShellArg (dirOf stateFile)}
          [[ -d $state_dir ]] || /usr/bin/install -d -m 0700 -o root -g wheel "$state_dir"
          [[ ! -L $state_dir ]]

          scratch=""
          mktemp -d -v scratch >/dev/null
          trap 'rm -rf -- "$scratch"' EXIT

          # Root opens the scratch file, the scan runs as the user, and fd buffers each repository's output whole
          scan=complete
          {
            /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe pkgs.fd} --show-errors --hidden --no-ignore \
              --one-file-system --prune --glob --type directory --type file ${pruneFlags} .git ${lib.escapeShellArg devRoot} \
              --exec ${lib.getExe scanRepo}
          } >"$scratch/dynamic" || {
            printf 'spotlight-exclusions: repo scan exited %s\n' "$?" >&2
            scan=failed
          }

          /usr/bin/mdutil -P ${lib.escapeShellArg volume} >"$scratch/volume.plist"
          /usr/bin/osascript -l JavaScript ${./spotlight.js} ${spotlightPolicy} "$scratch" "$scan"
          [[ $scan != failed ]]
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [LAUNCHD]

      config.launchd.daemons.spotlight-exclusions = {
        command = lib.escapeShellArg (lib.getExe spotlightCommand);
        serviceConfig = {
          Label = "${reverseDns}.spotlight-exclusions";
          ProcessType = "Background";
          StandardOutPath = "/var/log/spotlight-exclusions.log";
          StandardErrorPath = "/var/log/spotlight-exclusions.log";
          LowPriorityIO = true;
          LowPriorityBackgroundIO = true;
          RunAtLoad = true;
          StartInterval = 6 * 60 * 60;
          Nice = 15;
        };
      };
    };
}
