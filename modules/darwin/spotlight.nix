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
      homeDirectory = host.homeDir;
      inherit (host) devRoot;
      volume = "/System/Volumes/Data";
      exclusions = map (path: "${homeDirectory}/${path}") [
        "Library/Caches"
        "Library/Logs"
        "Library/Developer/Xcode/DerivedData"
        "Library/Application Support/Adobe/CEP/extensions"
        "Library/Application Support/Adobe/UXP"
        "Library/Application Support/Arc/User Data"
        "Library/Application Support/Blender"
        "Library/Application Support/Code"
        "Library/Application Support/Epic"
        "Library/Application Support/FileProvider"
        "Library/Application Support/Google"
        "Library/Application Support/McNeel"
        "Library/Application Support/Rasm"
        "Library/Application Support/dotnet"
        "Library/Application Support/Spotify/PersistentCache"
        "Library/Application Support/Superhuman/Cache"
        "Library/Application Support/Superhuman/Code Cache"
        "Library/Application Support/Superhuman/Service Worker"
        "Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite"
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
        |> map (
          ch:
          let
            lo = lib.toLower ch;
            hi = lib.toUpper ch;
          in
          if lo != hi then "[${lo}${hi}]" else ch
        )
        |> lib.concatStrings;

      # --- [OPERATIONS] -----------------------------------------------------------------
      reconcile = pkgs.writeText "spotlight-exclusions.js" ''
        ObjC.import('Foundation');
        ObjC.import('CoreServices');
        ObjC.bindFunction('_MDSetExclusion', ['int', ['id', 'int']]);
        ObjC.bindFunction('mkdir', ['int', ['string', 'unsigned short']]);
        ObjC.bindFunction('rmdir', ['int', ['string']]);

        const read = file => ObjC.unwrap($.NSString.stringWithContentsOfFileEncodingError(file, $.NSUTF8StringEncoding, null));
        const write = (file, rows) => $(JSON.stringify(rows)).writeToFileAtomicallyEncodingError(file, true, $.NSUTF8StringEncoding, null);

        function exclusion(path, excluded) {
          const missing = [];
          if (!excluded) {
            for (let parent = path; !$.NSFileManager.defaultManager.fileExistsAtPath(parent); parent = ObjC.unwrap($(parent).stringByDeletingLastPathComponent)) {
              missing.unshift(parent);
            }
          }
          const created = missing.filter(directory => $.mkdir(directory, 0o700) === 0);
          const status = created.length === missing.length ? $._MDSetExclusion($(path), Number(excluded)) : 'mkdir';
          created.reverse().forEach(directory => $.rmdir(directory));
          return status;
        }

        function run([input, state, prepared, configurationFile, volume]) {
          const paths = read(input).split('\0').filter(Boolean).map(path => path.replace(/\/+$/, ""));
          const queued = path => Number($(volume + path).lengthOfBytesUsingEncoding($.NSUTF8StringEncoding)) + 1;
          const queueable = path => queued(path) <= 0x400 && (queued(path) & 0x80) === 0;
          const settable = new Set(paths.filter(queueable));
          const covered = path => {
            for (let index = path.lastIndexOf('/'); index > 0; index = path.lastIndexOf('/', index - 1)) {
              if (settable.has(path.slice(0, index))) return true;
            }
            return false;
          };
          const desired = [...settable].filter(path => !covered(path));
          const previous = new Set($.NSFileManager.defaultManager.fileExistsAtPath(state) ? JSON.parse(read(state)) : []);
          const configuration = $.NSPropertyListSerialization.propertyListWithDataOptionsFormatError(
            $.NSData.dataWithContentsOfFile(configurationFile), 0, null, null);
          if (configuration.isNil()) throw new Error('Cannot read Spotlight volume configuration ' + configurationFile);
          const rows = configuration.objectForKey('Exclusions');
          const current = new Set(rows.isNil() ? [] : ObjC.deepUnwrap(rows).map(row => row.normalize()));
          const stored = path => current.has(path.normalize());
          const owned = new Set(desired.filter(path => previous.has(path) || !stored(path)));
          const managed = new Set([...owned, ...previous]);
          const changes = [...managed].filter(path => queueable(path) && owned.has(path) !== stored(path));
          if (!write(state, [...managed])) throw new Error('Cannot write pending Spotlight exclusions to ' + state);
          const failed = new Map(changes.map(path => [path, exclusion(path, owned.has(path))]).filter(([, status]) => status !== 0));
          if (!write(prepared, [...managed].filter(path => owned.has(path) !== failed.has(path)))) {
            throw new Error('Cannot write Spotlight exclusions to ' + prepared);
          }
          if (failed.size > 0) return [...failed].map(([path, status]) => 'spotlight-exclusions failed: ' + path + ' | ' + status).join('\n');
        }
      '';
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
            for directory in ${lib.escapeShellArg homeDirectory}/.*/ ${lib.escapeShellArg devRoot}/*/{.*,node_modules}/; do
              [[ -L ''${directory%/} ]] || printf '%s\0' "$directory"
            done
            devDirs=(${lib.escapeShellArg devRoot}/*/)
            if (( ''${#devDirs[@]} )); then
              fd --hidden --no-ignore --prune --glob .git --type directory --type file --print0 \
                ${lib.cli.toCommandLineShellGNU { } { exclude = map ciGlob generatedDirectories; }} \
                "''${devDirs[@]}" \
                | /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe scanRepos}
            fi
          } >"$work/desired"
          /usr/bin/mdutil -P ${volume} >"$work/volume.plist"
          /usr/bin/osascript -l JavaScript ${reconcile} "$work/desired" "$state" "$work/committed" "$work/volume.plist" ${volume}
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
