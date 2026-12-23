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
        |> map absolute
        |> lib.unique;
      command = pkgs.writeShellApplication {
        name = "spotlight-exclusions";
        text = ''
          shopt -s nullglob
          paths=(${lib.escapeShellArgs paths})
          for repository in ${lib.escapeShellArg host.devRoot}/*/.git; do
            mapfile -d "" -t ignored < <(
              /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe pkgs.git} -C "''${repository%.git}" \
                ls-files --others --ignored --exclude-standard --directory -z
            )
            wait "$!"
            paths+=("''${ignored[@]/#/"''${repository%.git}"}")
          done
          /usr/bin/osascript -l JavaScript ${./spotlight.js} ${volume} "''${ /usr/bin/mdutil -P ${volume}; }" "''${paths[@]%/}"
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
        "Library/Caches"
        "Library/Logs"
        "Library/Application Support/FileProvider"
        "Library/Developer/CoreSimulator"
        "Library/Developer/Xcode/DerivedData"
        "Library/Developer/Xcode/UserData/Previews"
      ];

      # --- [ACTIVATION]

      config.system.activationScripts.postActivation.text = lib.getExe command;
    };
}
