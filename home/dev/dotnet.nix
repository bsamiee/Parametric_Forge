{
  config,
  lib,
  pkgs,
  ...
}:
let
  dotnetRoot = config.programs.mise.globalConfig.settings.dotnet.dotnet_root;
  dotnet = "${dotnetRoot}/dotnet";
  root = "${config.xdg.dataHome}/dotnet-tools";
  tools = lib.mapAttrs (package: row: {
    inherit (row) commands version;
    label = "${package}@${row.version}";
    prefix = "${root}/${package}@${row.version}";
    feed = pkgs.linkFarm "${lib.toLower package}-feed" [
      {
        name = "${lib.toLower package}.${row.version}.nupkg";
        path = pkgs.fetchurl { inherit (row.asset) url hash; };
      }
    ];
  }) (import ../../overlays/manifest.nix).extensions.dotnet-tools.rows;
  commands = lib.concatMapAttrs (
    _: tool:
    lib.genAttrs tool.commands (
      command:
      pkgs.writeShellScriptBin command ''
        export DOTNET_ROOT="''${DOTNET_ROOT-${dotnetRoot}}"
        exec ${lib.escapeShellArg "${tool.prefix}/${command}"} "$@"
      ''
    )
  ) tools;
  install =
    package: tool:
    let
      prefix = lib.escapeShellArg tool.prefix;
      present = lib.concatMapStringsSep " && " (command: "[[ -x ${prefix}/${command} ]]") tool.commands;
    in
    ''
      { ${present}; } || { run rm -rf ${prefix} && run ${lib.escapeShellArg dotnet} tool install ${package} --version ${tool.version} --tool-path ${prefix} --source ${tool.feed} >/dev/null && ${present}; } || { echo "dotnet-tools failed: ${tool.label} | dotnet tool install" >&2; exit 1; }
    '';
in
{
  home.packages = lib.attrValues commands;

  home.activation = {
    dotnetTools = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
      (
        cd / && export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
        ${lib.concatStrings (lib.mapAttrsToList install tools)}
      )
    '';
    dotnetToolsPrune = lib.hm.dag.entryAfter [ "linkGeneration" "dotnetTools" ] ''
      (
        shopt -s nullglob
        declare -A keep=(${
          lib.concatMapStrings (tool: "[${lib.escapeShellArg tool.prefix}]=1 ") (lib.attrValues tools)
        })
        for dir in ${lib.escapeShellArg root}/*; do
          [[ -n ''${keep[$dir]-} ]] || run rm -rf "$dir" || echo "dotnet-tools failed: $dir | remove" >&2
        done
      )
    '';
  };
}
