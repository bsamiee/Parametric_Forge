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
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
    in
    {

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.activation.seedF3DPreferences =
        let
          directory = "${config.home.homeDirectory}/Library/Application Support/f3d";
          defaults = (pkgs.formats.json { }).generate "f3d-config.json" [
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
        in
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          f3dConfigDir=${lib.escapeShellArg directory}
          if [[ ! -e $f3dConfigDir/config.json && ! -L $f3dConfigDir/config.json && ! -e $f3dConfigDir/config.d && ! -L $f3dConfigDir/config.d ]]; then
            run mkdir -p -- "$f3dConfigDir"
            run ${lib.getExe' pkgs.coreutils "cp"} --update=none --no-preserve=mode -- ${defaults} "$f3dConfigDir/config.json"
          fi
        '';
    };
}
