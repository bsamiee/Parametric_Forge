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
      server = lib.getExe pkgs.local.sccache;
      environment = {
        SCCACHE_START_SERVER = "1";
        SCCACHE_NO_DAEMON = "1";
        SCCACHE_IDLE_TIMEOUT = "0";
        SCCACHE_CACHE_SIZE = "64G";
        inherit (config.home.sessionVariables) SCCACHE_DIR;
      }
      // lib.optionalAttrs isDarwin {
        SCCACHE_CACHE_MULTIARCH = "1";
      };
    in
    {

      # --- [USER_SERVICES] --------------------------------------------------------------

      systemd.user.services.sccache = lib.mkIf isLinux {
        Unit.Description = "Compiler cache server for Rust and C-family builds";
        Service = {
          ExecStart = server;
          Environment = lib.mapAttrsToList (name: value: "${name}=${value}") environment;
          Restart = "always";
        };
        Install.WantedBy = [ "default.target" ];
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.local.sccache ];

      # --- [SCCACHE] --------------------------------------------------------------------

      home.sessionVariables.SCCACHE_DIR = "${config.xdg.cacheHome}/sccache";

      # --- [LAUNCHD] --------------------------------------------------------------------

      launchd.agents.sccache = lib.mkIf isDarwin {
        enable = true;
        config = {
          ProgramArguments = [ server ];
          EnvironmentVariables = environment;
          ProcessType = "Standard";
          KeepAlive = true;
        };
      };
    };
}
