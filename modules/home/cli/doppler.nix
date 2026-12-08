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

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.doppler ];

      # --- [CONFIG_DIR] -----------------------------------------------------------------

      # DOPPLER_CONFIG_DIR prints a stderr banner on every call; the default ~/.doppler links to XDG
      home.file.".doppler".source = config.lib.file.mkOutOfStoreSymlink dopplerDir;

      # --- [SCOPES] ---------------------------------------------------------------------

      home.activation.configureDopplerScopes =
        let
          dopplerConfig = lib.escapeShellArg "${dopplerDir}/.doppler.yaml";
          dopplerScopes = {
            ${config.local.host.flakeRoot} = {
              project = "parametric-forge";
              config = "dev_machine";
            };
            "${config.local.host.devRoot}/Rasm" = {
              project = "rasm";
              config = "dev";
            };
          };
        in
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if [[ -s ${dopplerConfig} ]]; then
            ${withStamp {
              name = "doppler/scopes";
              paths = [ dopplerConfig ];
              body = lib.concatMapAttrsStringSep "\n" (scope: row: ''
                run ${lib.getExe pkgs.doppler} configure set \
                  ${lib.escapeShellArgs (lib.mapAttrsToList (key: value: "${key}=${value}") row)} \
                  --scope ${lib.escapeShellArg scope} --no-read-env --silent
              '') dopplerScopes;
            }}
          fi
        '';
    };
}
