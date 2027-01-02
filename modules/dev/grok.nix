{ projectRoots, ... }:
{
  # --- [GROK_BUILD] ---------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (pkgs.stdenv.hostPlatform) isLinux;
      worker =
        if isLinux then
          "${config.home.profileDirectory}/bin/cursor-agent"
        else
          "${config.home.homeDirectory}/.local/bin/cursor-agent";
      roots = projectRoots host user;
    in
    lib.mkIf
      (lib.any (role: lib.elem role host.roles) [
        "agent-host"
        "workstation"
      ])
      {

        # --- [WORKER]

        home.services.grok-worker = {
          process.argv = [
            worker
            "worker"
            "--name"
            host.name
            "--idle-release-timeout"
            "0"
          ]
          ++ lib.concatMap (root: [
            "--worker-dir"
            root
          ]) roots
          ++ lib.optional isLinux "--connect-workspace"
          ++ [ "start" ];
          systemd.service.serviceConfig = {
            Restart = "always";
            RestartSec = 5;
          };
        };
      };
}
