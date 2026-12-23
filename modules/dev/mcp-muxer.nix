{
  flake.modules.homeManager.dev =
    { config, ... }:
    let
      muxer = "${config.xdg.binHome}/mcp-muxer";
    in
    {

      # --- [SERVICE] --------------------------------------------------------------------

      home.services.mcp-muxer = {
        process = {
          argv = [ muxer ];
          flags = {
            "--logs-exporter" = "otlp";
            "--traces-exporter" = "otlp";
          };
        };
        systemd.service = {
          wantedBy = [ ];
          unitConfig.X-SwitchMethod = "restart";
        };
      };

      # --- [INSTALL_TRIGGERS] -----------------------------------------------------------

      launchd.agents.mcp-muxer.config.KeepAlive.PathState.${muxer} = true;
      systemd.user.paths.mcp-muxer = {
        Path.PathExists = muxer;
        Install.WantedBy = [ "default.target" ];
      };
    };
}
