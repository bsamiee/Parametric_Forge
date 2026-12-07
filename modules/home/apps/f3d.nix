{
  flake.modules.homeManager.media =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local.theme) roles;

      # --- [CONFIG] ---------------------------------------------------------------------
      f3dConfig = (pkgs.formats.json { }).generate "f3d-config.json" [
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
            raytracing = true;
            raytracing-denoise = true;
            raytracing-samples = 4;
          };
        }
      ];
    in
    {
      xdg.configFile."f3d/config.json".source = f3dConfig;
      home.file."Library/Application Support/f3d/config.json" = lib.mkIf isDarwin { source = f3dConfig; };
    };
}
