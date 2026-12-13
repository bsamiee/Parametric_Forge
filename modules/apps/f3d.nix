{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.f3d = {
    id = "app.f3d.F3D";
    path = "/Applications/F3D.app";
    cask = "f3d-app";
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
      byExtension = extensions: options: {
        match-type = "glob";
        match = "*.{${lib.concatStringsSep "," extensions}}";
        inherit options;
      };
      needsZUp = [
        "obj"
        "ply"
        "fbx"
      ];
      geometry = needsZUp ++ [
        "stl"
        "3ds"
        "step"
        "stp"
        "iges"
        "igs"
      ];
      scenes = [
        "glb"
        "gltf"
        "usd"
        "usda"
        "usdc"
        "usdz"
      ];
    in
    {

      # --- [CONFIG_FILES]

      local.initialFiles.f3d =
        let
          directory = "${config.home.homeDirectory}/Library/Application Support/f3d";
        in
        {
          target = "${directory}/config.json";
          existing = [ "${directory}/config.d" ];
          source = (pkgs.formats.json { }).generate "f3d-config.json" [
            {
              options =
                theme.hexOf {
                  background-color = roles.surface.base;
                  grid-color = roles.text.subtle;
                  backdrop-color = roles.surface.surface;
                  font-color = roles.text.primary;
                }
                // {
                  ambient-occlusion = true;
                  anti-aliasing = "taa";
                  blending = "ddp";
                  grid-absolute = true;
                  tone-mapping = true;
                };
            }
            (byExtension geometry { edges = true; })
            # Reader presets of F3D already apply Z-up to STL, 3DS, and the CAD formats
            (byExtension needsZUp { up = "+Z"; })
            (byExtension scenes {
              scene-hierarchy = true;
              raytracing = true;
              raytracing-denoise = true;
              raytracing-samples = 4;
            })
          ];
        };
    };
}
