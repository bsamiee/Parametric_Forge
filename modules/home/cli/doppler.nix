{ config, ... }:
let
  inherit (config.local) org;
in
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
      dopplerDir = "${config.xdg.configHome}/doppler";
      dopplerConfig = lib.escapeShellArg "${dopplerDir}/.doppler.yaml";
      dopplerScopes = lib.mapAttrs' (
        dir: lib.nameValuePair "${config.local.host.devRoot}/${dir}"
      ) org.dopplerScopes;
    in
    {
      home = {
        # --- [PACKAGES] -----------------------------------------------------------------
        packages = [ pkgs.doppler ];

        # --- [CONFIG_DIR] ---------------------------------------------------------------
        # DOPPLER_CONFIG_DIR prints a stderr banner on every call; the default ~/.doppler links to XDG.
        file.".doppler".source = config.lib.file.mkOutOfStoreSymlink dopplerDir;

        # --- [SCOPES] -------------------------------------------------------------------
        activation.configureDopplerScopes = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if [[ -s ${dopplerConfig} ]]; then
            ${withStamp {
              name = "doppler/scopes";
              hash = dopplerScopes |> builtins.toJSON |> builtins.hashString "sha256";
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
    };
}
