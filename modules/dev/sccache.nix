{
  config,
  lib,
  secretName,
  ...
}:
let
  store = "compiler-cache";
  chain = [
    "disk"
    "webdav"
  ];
  endpoint = program: "${config.local.network.services.${store}.url}/${program}";
  supervised = {
    SCCACHE_IDLE_TIMEOUT = "0";
    SCCACHE_NO_DAEMON = "1";
  };
  sandbox =
    pkgs:
    let
      inherit (pkgs.local.sccache.meta) mainProgram;
      directory = "$HOME/.local/cache/${mainProgram}";
    in
    {
      variables = {
        SCCACHE_DIR = directory;
        SCCACHE_MULTILEVEL_CHAIN = lib.concatStringsSep "," chain;
        SCCACHE_SERVER_UDS = "${directory}.sock";
        SCCACHE_WEBDAV_DISABLE_CREATE_DIR = "1";
        SCCACHE_WEBDAV_ENDPOINT = endpoint mainProgram;
        SCCACHE_WEBDAV_USERNAME = store;
      };
      services = [
        {
          name = mainProgram;
          start = "${
            lib.concatMapAttrsStringSep " " (name: value: "${name}=${value}") (
              supervised // { SCCACHE_START_SERVER = "1"; }
            )
          } exec ${mainProgram}";
          check = ''test -S "$SCCACHE_SERVER_UDS"'';
          stop = "${mainProgram} --stop-server";
          autostart = true;
        }
      ];
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.sandboxVariables = pkgs: (sandbox pkgs).variables;
  local.sandboxServices = pkgs: (sandbox pkgs).services;

  # --- [OUTPUTS] ------------------------------------------------------------------------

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
      configHome =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Application Support/Mozilla.sccache"
        else
          "${xdg.configHome}/${mainProgram}";
      directory = "${xdg.cacheHome}/${mainProgram}";
      socket = "${directory}.sock";
      environment = supervised // {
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
            "cache.multilevel" = { inherit chain; };
            "cache.disk" = {
              dir = directory;
              size = "64G";
            };
            "cache.webdav" = {
              endpoint = endpoint mainProgram;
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
