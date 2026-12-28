let
  library = "03.Digital Asset Database/03.Design Assets/02.Texture Assets/02.PBR Textures";
in
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.role-agent-host.programs.fuse.enable = true;

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {

    # --- [DARWIN]

    darwin =
      { config, ... }:
      {
        home.sessionVariables.MAHAK_LIBRARY = "${config.home.homeDirectory}/Library/CloudStorage/GoogleDrive-${config.local.user.workEmail}/My Drive/${library}";
      };

    # --- [AGENT_HOST]

    role-agent-host =
      { config, osConfig, ... }:
      let
        name = "scans";
        folder = "${config.xdg.stateHome}/${name}";
      in
      {
        home.sessionVariables.MAHAK_LIBRARY = folder;
        home.services.${name} = {
          process.argv = [
            "${config.home.profileDirectory}/bin/rclone"
            "mount"
            "--read-only"
            "--vfs-refresh"
            "--dir-cache-time=1000h"
            "drive_work:${library}"
            folder
          ];
          systemd.service = {
            environment.PATH = osConfig.security.wrapperDir;
            serviceConfig = {
              Type = "notify";
              StateDirectory = name;
              ExecStopPost = "-${osConfig.security.wrapperDir}/fusermount3 -uzq ${folder}";
              Restart = "on-failure";
              Slice = "background.slice";
            };
          };
        };
      };
  };
}
