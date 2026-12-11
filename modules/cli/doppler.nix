{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      withStamp,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      dopplerDir = "${config.xdg.configHome}/doppler";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.directories."700" = [ dopplerDir ];

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.doppler ];

      # --- [CONFIG_DIR] -----------------------------------------------------------------

      # DOPPLER_CONFIG_DIR prints a stderr banner on every call; the default ~/.doppler links to XDG
      home.file.".doppler".source = config.lib.file.mkOutOfStoreSymlink dopplerDir;

      # --- [SCOPES] ---------------------------------------------------------------------

      home.activation.configureDopplerScopes =
        let
          dopplerConfig = lib.escapeShellArg "${dopplerDir}/.doppler.yaml";
          dopplerScopes = lib.concatMapAttrs (
            repository: row:
            lib.optionalAttrs (row.doppler != null) {
              "${config.local.host.devRoot}/${repository}" = row.doppler;
            }
          ) config.local.user.repositories;
        in
        lib.hm.dag.entryAfter [ "linkGeneration" ] (withStamp {
          name = "doppler/scopes";
          paths = [ dopplerConfig ];
          body = lib.concatMapAttrsStringSep "\n" (scope: row: ''
            run ${lib.getExe pkgs.doppler} configure set \
              ${lib.escapeShellArgs (lib.mapAttrsToList (key: value: "${key}=${value}") row)} \
              --scope ${lib.escapeShellArg scope} --no-read-env --silent
          '') dopplerScopes;
        });
    };
}
