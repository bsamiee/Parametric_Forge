{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.f3d = {
    id = "app.f3d.F3D";
    path = "/Applications/F3D.app";
    cask = "f3d-app";
    localCask = true;
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { config, pkgs, ... }:
    let
      inherit (config.local.theme) roles;
    in
    {

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file."Library/Application Support/f3d/config.json".source =
        (pkgs.formats.json { }).generate "f3d-config.json"
          [
            {
              options = {
                background-color = roles.surface.base.hex;
                grid-color = roles.text.subtle.hex;
                backdrop-color = roles.surface.surface.hex;
                font-color = roles.text.primary.hex;
                ambient-occlusion = true;
                grid-absolute = true;
              };
            }
            {
              match-type = "glob";
              match = "*.{stl,obj,ply,step,stp,iges,igs,3ds,fbx}";
              options = {
                up = "+Z";
                edges = true;
              };
            }
            {
              match-type = "glob";
              match = "*.{glb,gltf,usd,usda,usdc,usdz}";
              options = {
                scene-hierarchy = true;
                raytracing = true;
                raytracing-denoise = true;
                raytracing-samples = 4;
              };
            }
          ];
    };
}
