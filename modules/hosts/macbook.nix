{ withSystem, ... }:
{

  # --- [MACBOOK] ------------------------------------------------------------------------

  local.hosts.macbook = {
    roles = [ "workstation" ];
    aspects = [ "media" ];
    cores = 8;
    jobs = 2;
    sandboxes = { };
    stateVersion = {
      os = 7;
      hm = "27.05";
    };
    os = [
      {
        local.nix.storeUuid = "DF3F5213-C3A9-46FB-8795-8F6AD98351A3";
        local.power.batterySleep = 15;
      }
      ({ config, ... }: { local.spotlight.paths = [ "${config.local.host.devRoot}/Rasm-Assets" ]; })
    ];
    hm = [
      { home.sessionVariables.BAMBU_MODEL = "h2c"; }
      (
        { lib, pkgs, ... }:
        {
          local.activationStamps.retireNpmRea = { };
          home.activation.retireNpmRea = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            run rm -rf -- ~/.local/bin/rea{,-agents} ~/.local/lib/node_modules/rea-agents
            run ${lib.getExe pkgs.yq-go} -i 'del(.mcpServers.rea)' ~/.t3/userdata/settings.json
          '';
        }
      )
      (
        { config, lib, ... }:
        let
          inherit (config.local) host;
          root = "${host.devRoot}/Rasm-Assets/sdks";
          references = withSystem host.system (
            { config, ... }: lib.filterAttrs (name: _: lib.hasSuffix "-sdk-reference" name) config.local.apps
          );
        in
        {
          local.activationStamps.sdkReferences.existPaths = [ root ];
          home.activation.sdkReferences = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            [[ -d ${lib.escapeShellArg root} ]] || exit 0
            ${lib.concatMapAttrsStringSep "\n" (
              name: app:
              "run ${lib.getExe app} ${lib.escapeShellArg "${root}/${lib.removeSuffix "-sdk-reference" name}"}"
            ) references}
          '';
        }
      )
    ];
  };
}
