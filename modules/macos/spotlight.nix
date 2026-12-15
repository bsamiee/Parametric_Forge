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
      cfg = config.local.spotlight;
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
          git -c core.fsmonitor=false -C "$repository" ls-files --others --ignored --exclude-standard --directory -z </dev/null |
            mapfile -d "" -C emit -c 1
        '';
      };
      scanRepos = pkgs.writeShellApplication {
        name = "spotlight-scan-repos";
        runtimeInputs = [
          pkgs.fd
          pkgs.parallel
        ];
        text = ''
          fd --show-errors --hidden --no-ignore --one-file-system --prune --glob .git --type directory --type file --print0 \
            ${pruneFlags} -- "$1" |
            parallel --plain --null --jobs ${toString cfg.scanJobs} --halt soon,fail=1 ${lib.getExe scanRepo}
        '';
      };
      spotlightCommand = pkgs.writeShellApplication {
        name = "spotlight-exclusions";
        text = ''
          shopt -s array_expand_once inherit_errexit
          enable mktemp rm stat
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
          state_dir=${lib.escapeShellArg (dirOf stateFile)}
          [[ -d $state_dir ]] || /usr/bin/install -d -m 0700 -o root -g wheel "$state_dir"
          [[ ! -L $state_dir ]]
          exec 9>>"$state_dir/lock"
          /usr/bin/lockf -t ${toString cfg.lockTimeout} 9

          scratch=""
          mktemp -d -v scratch >/dev/null
          trap 'rm -rf -- "$scratch"' EXIT

          volume=${lib.escapeShellArg volume}
          dev_root=${lib.escapeShellArg devRoot}
          scan=unavailable
          declare -A dev_st=() vol_st=()
          # Dynamic exclusions apply only while the development root shares the Data volume; stderr warnings never abort a clean scan
          if [[ -d $dev_root && ! -L $dev_root ]] && stat -A dev_st "$dev_root" && stat -A vol_st "$volume" &&
            [[ ''${dev_st[device]} == "''${vol_st[device]}" ]]; then
            rc=0
            if { /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe scanRepos} "$dev_root"; } >"$scratch/dynamic" 2>"$scratch/scan.err"; then
              scan=complete
            else
              rc=$?
              scan=failed
              printf 'spotlight-exclusions: repo scan exited %s\n' "$rc" >&2
            fi
            [[ ! -s $scratch/scan.err ]] || /bin/cat -- "$scratch/scan.err" >&2
          fi

          /usr/bin/mdutil -P "$volume" >"$scratch/volume.plist"
          /usr/bin/osascript -l JavaScript ${./spotlight.js} ${spotlightPolicy} "$scratch" "$scan"
          [[ $scan != failed ]]
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.spotlight = {
        scanJobs = lib.mkOption {
          type = lib.types.ints.positive;
          default = 4;
          description = "Concurrent repository scans, with each repository's NUL-delimited output kept together.";
        };
        lockTimeout = lib.mkOption {
          type = lib.types.ints.positive;
          default = 30;
          description = "Seconds to wait for the Spotlight exclusions lock.";
        };
        throttleInterval = lib.mkOption {
          type = lib.types.ints.positive;
          default = 300;
          description = "Minimum seconds between Spotlight exclusions daemon runs.";
        };
        startInterval = lib.mkOption {
          type = lib.types.ints.positive;
          default = 6 * 60 * 60;
          description = "Periodic interval in seconds for the Spotlight exclusions daemon.";
        };
      };

      # --- [PACKAGES]

      config.environment.systemPackages = [ spotlightCommand ];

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
          ThrottleInterval = cfg.throttleInterval;
          StartInterval = cfg.startInterval;
          Nice = 15;
        };
      };
    };
}
