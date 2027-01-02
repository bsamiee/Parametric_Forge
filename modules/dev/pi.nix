{
  agentVariables,
  lib,
  site,
  ...
}:
{

  # --- [PI] -----------------------------------------------------------------------------

  flake.modules.homeManager.dev =
    {
      config,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      piDir = "${config.home.homeDirectory}/${site.agents.piDir}";
      shellCommandPrefix =
        "export "
        + lib.concatMapAttrsStringSep " " (
          name: value: "${name}=${lib.escapeShellArg value}"
        ) agentVariables;
      pgrep = if isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
    in
    {

      # --- [SETTINGS]

      programs.pi-coding-agent = {
        enable = true;
        package = lib.mkDefault null;
        mutableSettings = true;
        configDir = piDir;
        settings = { inherit shellCommandPrefix; };
      };

      # --- [CONFIG_FILES]

      home.file."${piDir}/extensions/plugins.ts".source = ./pi.ts;

      # --- [ACTIVATION]

      local.activationStamps.piCodingAgentMutableSettings = {
        key = builtins.toJSON config.programs.pi-coding-agent.settings;
        existPaths = [ "${piDir}/settings.json" ];
      };

      # --- [CLEANERS]

      local.redeploy.cleaners.pi = ''
        shopt -s nullglob
        ${pgrep} -x pi >/dev/null 2>&1 || for dir in ${lib.escapeShellArg "${piDir}/sessions"}/*; do
          [[ -d $dir ]] || continue
          logs=("$dir"/*.jsonl)
          (( ''${#logs[@]} )) || continue
          cwd=$(${lib.getExe pkgs.jq} -rn 'first(inputs.cwd | strings)' -- "''${logs[0]}" 2>/dev/null || :)
          [[ -n $cwd && ! -d $cwd ]] || continue
          rm -rf -- "$dir"
        done
      '';
    };
}
