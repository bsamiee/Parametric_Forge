{ secretName, ... }:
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
      opnix = config.programs.onepassword-secrets;
      store = "compiler-cache";
      configHome =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Application Support/Mozilla.sccache"
        else
          "${xdg.configHome}/${mainProgram}";
      directory = "${xdg.cacheHome}/${mainProgram}";
      socket = "${directory}.sock";
      environment = {
        SCCACHE_IDLE_TIMEOUT = "0";
        SCCACHE_NO_DAEMON = "1";
        SCCACHE_SERVER_UDS = socket;
      };
      server = pkgs.writeShellScript "${mainProgram}-server" ''
        ${lib.getExe pkgs.local.sccache} --stop-server >/dev/null 2>&1
        SCCACHE_START_SERVER=1 exec ${lib.getExe pkgs.local.sccache}
      '';
      configuration =
        lib.generators.toINI
          { mkKeyValue = lib.generators.mkKeyValueDefault { mkValueString = builtins.toJSON; } " = "; }
          {
            "cache.multilevel".chain = [
              "disk"
              "webdav"
            ];
            "cache.disk" = {
              dir = directory;
              size = "64G";
            };
            "cache.webdav" = {
              endpoint = "${config.local.site.network.services.${store}.url}/${mainProgram}";
              username = store;
              password = opnix.placeholder.${secretName "SCCACHE_WEBDAV_PASSWORD"};
              disable_create_dir = true;
            };
          };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.local.sccache ];

      # --- [SCCACHE] --------------------------------------------------------------------

      home.sessionVariables =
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
          SCCACHE_SERVER_UDS = socket;
        };
      programs.onepassword-secrets.templates.${mainProgram} = {
        path = "${configHome}/config";
        content = configuration;
      };

      # --- [SERVICE] --------------------------------------------------------------------

      home.services.${mainProgram} = {
        process.argv = [
          server
          (builtins.hashString "sha256" configuration)
        ];
        systemd.service = {
          inherit environment;
          serviceConfig = {
            Restart = "always";
            Slice = "background.slice";
          };
        };
      };
      launchd.agents.${mainProgram}.config.EnvironmentVariables = environment;
    };
}
