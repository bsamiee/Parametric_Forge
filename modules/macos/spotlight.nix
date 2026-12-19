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
          mapfile -d "" -t found < <(
            /usr/bin/sudo -H -u ${lib.escapeShellArg user.username} ${lib.getExe pkgs.fd} --no-ignore --one-file-system --prune \
              --type directory --ignore-case --print0 ${lib.escapeShellArg "^(${lib.concatStringsSep "|" spotlight.names})$"} \
              ${lib.escapeShellArg host.devRoot}
          )
          /usr/bin/osascript -l JavaScript ${./spotlight.js} "''${ /usr/bin/mdutil -P ${volume}; }" \
            ${lib.escapeShellArgs paths} "''${found[@]}"
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.spotlight = {
        paths = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
        names = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
      };

      # --- [DEFINITIONS]

      config.local.spotlight = {
        paths = [
          "Library/Caches"
          "Library/Logs"
          "Library/Application Support/FileProvider"
          "Library/Developer/CoreSimulator"
          "Library/Developer/Xcode/DerivedData"
          "Library/Developer/Xcode/UserData/Previews"
        ];
        names = [
          "sdk"
          "sdks"
        ];
      };

      # --- [ACTIVATION]

      config.system.activationScripts.postActivation.text = ''
        ${lib.getExe command} || printf '\e[1;31merror: spotlight-exclusions exited %d\e[0m\n' "$?" >&2
      '';
    };
}
