{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.blender = {
    id = "org.blenderfoundation.blender";
    path = "/Applications/Blender.app";
    cask = "blender@daily";
    localCask = true;
    greedy = true;
    extensions = [ "blend" ];
    spotlightExclude = [ "Library/Application Support/Blender" ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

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
      local.redeploy.cleaners = {
        blender-debug = {
          tier = "fast";
          command = ''
            tmp=''${TMPDIR:-''${ /usr/bin/getconf DARWIN_USER_TEMP_DIR; }}
            [[ -n $tmp && -d ''${tmp%/}/blender-debug ]] || exit 0
            stale=()
            while IFS= read -r -d "" file; do
              pid=''${file##*/}
              kill -0 "''${pid%.*}" 2>/dev/null || stale+=("$file")
            done < <(
              fd --hidden --no-ignore --max-depth 1 --type f --changed-before 1d --print0 '^[0-9]+\.(arming|stacks|listening|port)$' "''${tmp%/}/blender-debug"
            )
            wait "$!"
            (( ''${#stale[@]} == 0 )) || rm -f -- "''${stale[@]}"
          '';
        };
        cycles = {
          tier = "deep";
          unlessRunning = "Blender";
          prune.${"${config.xdg.cacheHome}/cycles"} = 60;
        };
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
