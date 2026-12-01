{
  config,
  lib,
  pkgs,
  ...
}: let
  toolRows = (import ../../../../overlays/manifest.nix).extensions.uv-tools.rows;
  toolRoot = "${config.xdg.dataHome}/uv-tools";
  uv = "${pkgs.uv-current}/bin/uv";
  requirement = package: row: let
    named = "${package}${lib.optionalString (row ? extras) "[${lib.concatStringsSep "," row.extras}]"}";
  in
    if row ? git
    then "${named} @ git+${row.git}@${row.version}${lib.optionalString (row ? subdirectory) "#subdirectory=${row.subdirectory}"}"
    else "${named}==${row.version}";
  withArguments = row: lib.concatMapStrings (dep: "--with ${lib.escapeShellArg dep} ") (row.withPackages or []);
  commands = lib.concatMapAttrs (package: row:
    lib.genAttrs row.commands (command:
      pkgs.writeShellScriptBin command ''
        UV_TOOL_DIR=${lib.escapeShellArg "${toolRoot}/tools"} exec ${pkgs.uv-current}/bin/uvx ${withArguments row}--from ${lib.escapeShellArg (requirement package row)} ${command} "$@"
      ''))
  toolRows;
  present = row: lib.concatMapStringsSep " && " (command: "[[ -x ${lib.escapeShellArg "${toolRoot}/bin/${command}"} ]]") row.commands;
  toolNames = map (package: lib.toLower (lib.concatStringsSep "-" (lib.filter builtins.isString (builtins.split "[-_.]+" package)))) (lib.attrNames toolRows);
  toolEnv = "export UV_TOOL_DIR=${lib.escapeShellArg "${toolRoot}/tools"} UV_TOOL_BIN_DIR=${lib.escapeShellArg "${toolRoot}/bin"}";
in {
  xdg.configFile."uv/.python-version".text = "3.13\n";

  home = {
    packages = lib.attrValues commands;
    extraActivationPath = [config.programs.git.package];
    activation = {
      uvTools = lib.hm.dag.entryBetween ["linkGeneration"] ["writeBoundary"] ''
        (
          ${toolEnv}
          ${lib.concatStrings (lib.mapAttrsToList (package: row: ''
            if ! error="$(run ${uv} tool install -q ${withArguments row}${lib.escapeShellArg (requirement package row)} 2>&1)"; then
              cause="''${error##*$'\n'}" && echo "uv-tools failed: ${requirement package row} | ''${cause#"''${cause%%[! ]*}"}" >&2
              exit 1
            fi
            { ${present row}; } || { echo "uv-tools failed: ${requirement package row} | entrypoint missing" >&2; exit 1; }
          '')
          toolRows)}
        )
      '';
      uvToolsPrune = lib.hm.dag.entryAfter ["linkGeneration" "uvTools"] ''
        (
          ${toolEnv}
          for environment in "$UV_TOOL_DIR"/*/; do
            name="''${environment%/}" && name="''${name##*/}"
            [[ -d $environment && " ${toString toolNames} " != *" $name "* ]] || continue
            run ${uv} tool uninstall -q "$name" || echo "uv-tools failed: $name | uninstall" >&2
          done
        )
      '';
    };
  };
}
