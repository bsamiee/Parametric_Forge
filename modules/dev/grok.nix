{
  inputs,
  projectRoots,
  site,
  ...
}:
{

  # --- [GROK_BUILD] ---------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (pkgs.stdenv.hostPlatform) isLinux system;
      grok = inputs.llm-agents.packages.${system}.grok;
      grokConfig = "${config.home.homeDirectory}/${site.agents.grokConfig}";
    in
    {

      # --- [PACKAGES]

      home.packages = [ grok ];

      # --- [CONFIG_FILES]

      local.activationStamps.grokConfig = {
        key = builtins.toJSON site.agents.grok;
        existPaths = [ grokConfig ];
      };
      home.activation.grokConfig = lib.hm.dag.entryAfter [ "linkGeneration" ] (
        lib.hm.generators.mkImpureConfigMerger {
          inherit pkgs;
          format = "toml";
          path = grokConfig;
          empty = "{}";
          mode = "600";
          staticSettings = (pkgs.formats.toml { }).generate "grok-config.toml" site.agents.grok;
          jqOperation = "$dynamic * $static";
        }
      );

      # --- [WORKER]

      home.services.grok-worker =
        lib.mkIf
          (lib.any (role: lib.elem role host.roles) [
            "agent-host"
            "workstation"
          ])
          {
            process.argv = [
              (lib.getExe' grok "cursor-agent")
              "worker"
              "--name"
              host.name
              "--idle-release-timeout"
              "0"
            ]
            ++ lib.concatMap (root: [
              "--worker-dir"
              root
            ]) (projectRoots host user)
            ++ lib.optional isLinux "--connect-workspace"
            ++ [ "start" ];
            systemd.service.serviceConfig = {
              Restart = "always";
              RestartSec = 5;
            };
          };
    };
}
