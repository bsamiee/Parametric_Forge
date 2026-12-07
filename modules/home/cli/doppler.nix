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
      inherit (config.local) host;

      # --- [SCOPES] ---------------------------------------------------------------------
      dopplerDir = "${config.xdg.configHome}/doppler";
      dopplerConfig = "${dopplerDir}/.doppler.yaml";
      dopplerScopes = lib.mapAttrs' (dir: lib.nameValuePair "${host.devRoot}/${dir}") org.dopplerScopes;
    in
    {
      home = {
        packages = [ pkgs.doppler ];

        # --- [CONFIG_DIR] ---------------------------------------------------------------
        # DOPPLER_CONFIG_DIR prints a stderr banner on every call; symlink keeps XDG quiet.
        file.".doppler".source = config.lib.file.mkOutOfStoreSymlink "${config.xdg.configHome}/doppler";

        # --- [ACTIVATION] ---------------------------------------------------------------
        # Native Doppler directory scoping replaces .envrc / .config/mise.toml across Zsh, Bash, and agents.
        activation.configureDopplerScopes = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if [[ -s ${lib.escapeShellArg dopplerConfig} ]]; then
            ${withStamp {
              name = "doppler/scopes";
              hash = dopplerScopes |> builtins.toJSON |> builtins.hashString "sha256";
              paths = [ (lib.escapeShellArg dopplerConfig) ];
              body = lib.concatMapAttrsStringSep "\n" (scope: row: ''
                run ${lib.getExe pkgs.doppler} configure set \
                  ${lib.escapeShellArg "project=${row.project}"} \
                  ${lib.escapeShellArg "config=${row.config}"} \
                  --scope ${lib.escapeShellArg scope} \
                  --config-dir ${lib.escapeShellArg dopplerDir} \
                  --no-read-env --silent
              '') dopplerScopes;
            }}
          fi
        '';
      };
    };
}
