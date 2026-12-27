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
      inherit (config.local) host user spotlight;
      volume = "/System/Volumes/Data";
      absolute = path: "${lib.optionalString (!lib.hasPrefix "/" path) "${host.homeDir}/"}${path}";
      paths =
        spotlight.paths
        ++ lib.concatMap (app: app.spotlightExclude) (lib.attrValues config.local.site.applications)
        |> map (path: lib.removeSuffix "/" (absolute path))
        |> lib.unique;
      command = pkgs.writeShellApplication {
        name = "spotlight-exclusions";
        text = ''
          shopt -s nullglob
          static=(${lib.escapeShellArgs paths})
          paths=("''${static[@]}")
          for repository in ${lib.escapeShellArg host.devRoot}/*/.git; do
            repo=''${repository%/.git}
            for root in "''${static[@]}"; do
              case $repo in
                "$root" | "$root"/*) continue 2 ;;
              esac
            done
            mapfile -d "" -t ignored < <(
              /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe pkgs.git} -C "$repo" \
                ls-files --others --ignored --exclude-standard --directory -z
            )
            wait "$!"
            for entry in "''${ignored[@]}"; do
              case /$entry in
                */.* | *.noindex/*) ;;
                */) paths+=("$repo/''${entry%/}") ;;
              esac
            done
          done
          plist=''${ /usr/bin/mdutil -P ${volume}; }
          /usr/bin/osascript -l JavaScript ${./spotlight.js} ${volume} "$plist" "''${paths[@]}"
        '';
      };
    in
    {

      # --- [OPTIONS]

      options.local.spotlight.paths = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
      };

      # --- [DEFINITIONS]

      config.local.spotlight.paths = [
        "${host.devRoot}/.worktrees"
        "Library/Caches"
        "Library/Logs"
        "Library/Application Support/FileProvider"
        "Library/Application Support/roslyn-cache"
        "Library/Application Support/roslyn-codelens"
        "Library/Application Support/t3code-v2"
        "Library/Developer/CoreSimulator"
        "Library/Developer/Xcode/DerivedData"
        "Library/Developer/Xcode/UserData/Previews"
      ];

      # --- [ACTIVATION]

      config.system.activationScripts.postActivation.text = lib.getExe command;
    };
}
