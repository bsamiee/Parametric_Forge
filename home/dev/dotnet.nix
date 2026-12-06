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
  manifest =
    tools
    |> lib.mapAttrsToList (
      package: tool:
      lib.concatStringsSep "|" [
        package
        tool.version
        tool.label
        tool.prefix
        (toString tool.feed)
        (lib.concatStringsSep ":" tool.commands)
      ]
    )
    |> lib.concatLines
    |> pkgs.writeText "dotnet-tools.table";
in
{
  home.packages = lib.attrValues commands;

  home.activation = {
    dotnetTools = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
      if [[ -x ${lib.escapeShellArg dotnet} ]]; then
        (
          cd / && export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
          cmds_ok() {
            local prefix=$1 c
            local -a cs=()
            IFS=: read -ra cs <<<"$2"
            for c in "''${cs[@]}"; do [[ -x "$prefix/$c" ]] || return 1; done
          }
          while IFS='|' read -r pkg ver label prefix feed cmds; do
            if ! cmds_ok "$prefix" "$cmds"; then
              if ! {
                run rm -rf "$prefix" \
                  && run ${lib.escapeShellArg dotnet} tool install "$pkg" --version "$ver" --tool-path "$prefix" --source "$feed" >/dev/null \
                  && { [[ -v DRY_RUN ]] || cmds_ok "$prefix" "$cmds"; }
              }; then
                echo "dotnet-tools failed: $label | dotnet tool install" >&2
                exit 1
              fi
            fi
          done <${manifest}
        )
      else
        echo "WARNING: dotnet-tools skipped (${dotnet} not bootstrapped yet; install dotnet via mise, then switch again)" >&2
      fi
    '';
    dotnetToolsPrune = lib.hm.dag.entryAfter [ "linkGeneration" "dotnetTools" ] ''
      (
        shopt -s nullglob
        declare -A keep=(${
          tools
          |> lib.attrValues
          |> map (tool: "[${lib.escapeShellArg tool.prefix}]=1")
          |> lib.concatStringsSep " "
        })
        for dir in ${lib.escapeShellArg root}/*; do
          [[ -n ''${keep[$dir]-} ]] || run rm -rf "$dir" || echo "dotnet-tools failed: $dir | remove" >&2
        done
      )
    '';
  };
}
