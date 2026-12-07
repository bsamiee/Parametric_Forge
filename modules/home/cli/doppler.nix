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
      ...
    }:
    let
      inherit (config.local) host;

      # --- [SCOPES] ---------------------------------------------------------------------
      dopplerDir = "${config.xdg.configHome}/doppler";
      dopplerConfig = "${dopplerDir}/.doppler.yaml";
      dopplerScopeStamp = "${config.xdg.stateHome}/doppler/scopes.stamp";
      dopplerScopes = {
        ${host.flakeRoot} = {
          project = org.slug;
          config = "dev_machine";
        };
        "${host.devRoot}/Rasm" = {
          project = "rasm";
          config = "dev";
        };
      };
      dopplerScopeHash = dopplerScopes |> builtins.toJSON |> builtins.hashString "sha256";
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
          doppler_config=${lib.escapeShellArg dopplerConfig}
          stamp_file=${lib.escapeShellArg dopplerScopeStamp}
          if [[ -s $doppler_config ]]; then
            doppler_body=$(<"$doppler_config")
            scopes_present=1
            _scopes=(${lib.escapeShellArgs (lib.attrNames dopplerScopes)})
            for _scope in "''${_scopes[@]}"; do
              [[ $doppler_body == *"$_scope"* ]] || scopes_present=0
            done
            if ((scopes_present)) && [[ -f $stamp_file && $(<"$stamp_file") == ${lib.escapeShellArg dopplerScopeHash} ]]; then
              verboseEcho "Doppler directory scopes match manifest; skipping doppler configure"
            else
              ${lib.concatMapAttrsStringSep "\n" (scope: row: ''
                run ${lib.getExe pkgs.doppler} configure set \
                  ${lib.escapeShellArg "project=${row.project}"} \
                  ${lib.escapeShellArg "config=${row.config}"} \
                  --scope ${lib.escapeShellArg scope} \
                  --config-dir ${lib.escapeShellArg dopplerDir} \
                  --no-read-env --silent
              '') dopplerScopes}
              if [[ ! -v DRY_RUN ]]; then
                ${pkgs.coreutils}/bin/install -d -m 0700 "''${stamp_file%/*}"
                printf '%s\n' ${lib.escapeShellArg dopplerScopeHash} >"$stamp_file"
              fi
            fi
          fi
        '';
      };
    };
}
