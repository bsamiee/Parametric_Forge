{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      muxer = "${config.xdg.binHome}/mcp-muxer";
    in
    {

      # --- [LAUNCHD] --------------------------------------------------------------------

      launchd.agents.mcp-muxer = lib.mkIf isDarwin {
        enable = true;
        config = {
          ProgramArguments = [ muxer ];
          ProcessType = "Standard";
          KeepAlive.PathState.${muxer} = true;
        };
      };

      # --- [USER_SERVICES] --------------------------------------------------------------

      systemd.user = lib.mkIf isLinux {
        services.mcp-muxer = {
          Unit.Description = "Stdio MCP servers over HTTP for every agent session";
          Service.ExecStart = muxer;
        };
        paths.mcp-muxer = {
          Unit.Description = "Starts the MCP muxer once it is installed";
          Path.PathExists = muxer;
          Install.WantedBy = [ "default.target" ];
        };
      };
    };
}
