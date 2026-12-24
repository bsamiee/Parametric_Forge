{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config) xdg;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (pkgs.local.sccache.meta) mainProgram;
      store = "compiler-cache";
      configHome =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Application Support/Mozilla.sccache"
        else
          "${xdg.configHome}/${mainProgram}";
      directory = "${xdg.cacheHome}/${mainProgram}";
      socket = "${directory}.sock";
      endpoint = "${config.local.site.network.services.${store}.url}/${mainProgram}";
      configuration = (pkgs.formats.toml { }).generate "sccache.toml" {
        cache = {
          multilevel.chain = [
            "disk"
            "webdav"
          ];
          disk = {
            dir = directory;
            size = "64G";
          };
          webdav = {
            inherit endpoint;
            disable_create_dir = true;
          };
        };
      };
      variables =
        lib.genAttrs (
          [
            "RUSTC_WRAPPER"
            "CMAKE_C_COMPILER_LAUNCHER"
            "CMAKE_CXX_COMPILER_LAUNCHER"
          ]
          ++ lib.optionals isDarwin [
            "CMAKE_OBJC_COMPILER_LAUNCHER"
            "CMAKE_OBJCXX_COMPILER_LAUNCHER"
          ]
        ) (_: mainProgram)
        // {
          SCCACHE_BASEDIRS = config.home.sessionVariables.CARGO_HOME;
          SCCACHE_SERVER_UDS = socket;
          SCCACHE_WEBDAV_DISABLE_CREATE_DIR = "1";
          SCCACHE_WEBDAV_ENDPOINT = endpoint;
          SCCACHE_WEBDAV_USERNAME = store;
        };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.local.sccache ];

      # --- [SCCACHE] --------------------------------------------------------------------

      home.sessionVariables = variables;
      home.file."${configHome}/config".source = configuration;

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps.sccacheServer.key = "${pkgs.local.sccache}:${configuration}:${builtins.toJSON variables}";
      home.activation.sccacheServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        [[ ! -S ${lib.escapeShellArg socket} ]] || run env SCCACHE_SERVER_UDS=${lib.escapeShellArg socket} ${lib.getExe pkgs.local.sccache} --stop-server >/dev/null 2>&1 || true
      '';
    };
}
