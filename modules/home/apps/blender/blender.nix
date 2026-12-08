{ config, ... }:
let
  pin = config.local.manifest.pins.debugpy;
in
{
  flake.modules.homeManager.media =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      scripts = "${config.xdg.dataHome}/blender/scripts";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      # A Blender process that exits without cleanup leaves its debug_endpoint.py records behind
      local.maintenance.tasks = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        blender-debug.text = ''
          tmp=''${TMPDIR:-''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }}
          while IFS= read -r file; do
            pid=''${file##*/}
            kill -0 "''${pid%.*}" 2>/dev/null || rm -f -- "$file" || status=$?
          done < <(find "''${tmp%/}/blender-debug" -maxdepth 1 -type f -mtime +1 -regex '.*/[0-9]+\.[a-z]+' 2>/dev/null)
        '';
        cycles = {
          weekly = true;
          text = ''
            /usr/bin/pgrep -qx Blender || prune 60 ${lib.escapeShellArg "${config.xdg.cacheHome}/cycles"}
          '';
        };
      };

      # --- [BLENDER] --------------------------------------------------------------------

      home.sessionVariables.BLENDER_SYSTEM_SCRIPTS = scripts;

      # --- [SCRIPTS] --------------------------------------------------------------------

      home.file = {
        "${scripts}/modules/debugpy".source = "${
          pkgs.runCommand "blender-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
            unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
          ''
        }/debugpy";
        "${scripts}/startup".source = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.fileFilter (file: file.hasExt "py") ./.;
        };
      };
    };
}
