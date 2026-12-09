{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      unpackDebugpy,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      scripts = "${config.xdg.dataHome}/blender/scripts";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      # A Blender process that exits without cleanup leaves its debug_endpoint.py records behind
      local.maintenance.tasks = {
        blender-debug = ''
          if tmp=''${TMPDIR:-''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }} && [[ -n $tmp ]]; then
            while IFS= read -r file; do
              pid=''${file##*/}
              kill -0 "''${pid%.*}" 2>/dev/null || rm -f -- "$file" || status=$?
            done < <(find "''${tmp%/}/blender-debug" -maxdepth 1 -type f -mtime +1 -regex '.*/[0-9]+\.[a-z]+' 2>/dev/null)
          else
            status=$?
          fi
        '';
        cycles = ''
          /usr/bin/pgrep -qx Blender || prune 60 ${lib.escapeShellArg "${config.xdg.cacheHome}/cycles"}
        '';
      };

      # --- [BLENDER] --------------------------------------------------------------------

      home.sessionVariables.BLENDER_SYSTEM_SCRIPTS = scripts;

      # --- [SCRIPTS] --------------------------------------------------------------------

      home.file = {
        "${scripts}/modules/debugpy".source = "${unpackDebugpy "blender-debugpy"}/debugpy";
        "${scripts}/startup".source = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.fileFilter (file: file.hasExt "py") ./.;
        };
      };
    };
}
