{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      dopplerDir = "${config.xdg.configHome}/doppler";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local = {
        directories."700" = [ dopplerDir ];
        activationStamps.configureDopplerScopes.paths = [
          (lib.escapeShellArg "${dopplerDir}/.doppler.yaml")
        ];
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.doppler ];

      # --- [CONFIG_DIR] -----------------------------------------------------------------

      # DOPPLER_CONFIG_DIR prints a stderr banner on every call; the default ~/.doppler links to XDG
      home.file.".doppler".source = config.lib.file.mkOutOfStoreSymlink dopplerDir;

      # --- [SCOPES] ---------------------------------------------------------------------

      home.activation.configureDopplerScopes =
        let
          dopplerScopes = lib.concatMapAttrs (
            repository: row:
            lib.optionalAttrs (row.doppler != null) {
              "${config.local.host.devRoot}/${repository}" = row.doppler;
            }
          ) config.local.user.repositories;
        in
        lib.hm.dag.entryAfter [ "linkGeneration" ] (
          lib.concatMapAttrsStringSep "\n" (scope: row: ''
            run ${lib.getExe pkgs.doppler} configure set \
              ${lib.escapeShellArgs (lib.mapAttrsToList (key: value: "${key}=${value}") row)} \
              --scope ${lib.escapeShellArg scope} --no-read-env --silent
          '') dopplerScopes
        );
    };
}
