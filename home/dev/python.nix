{
  config,
  lib,
  pkgs,
  ...
}:
let
  toolRows = (import ../../overlays/manifest.nix).extensions.uv-tools.rows;
  toolRoot = "${config.xdg.dataHome}/uv-tools";
  uv = lib.getExe pkgs.local.uv;
  requirement =
    package: row:
    let
      named = "${package}${lib.optionalString (row ? extras) "[${lib.concatStringsSep "," row.extras}]"}";
    in
    if row ? git then
      "${named} @ git+${row.git}@${row.version}${
        lib.optionalString (row ? subdirectory) "#subdirectory=${row.subdirectory}"
      }"
    else
      "${named}==${row.version}";
  normalize =
    package:
    builtins.split "[-_.]+" package
    |> lib.filter builtins.isString
    |> lib.concatStringsSep "-"
    |> lib.toLower;
  commands = lib.concatMapAttrs (
    _: row:
    lib.genAttrs row.commands (
      command:
      pkgs.writeShellScriptBin command ''
        exec ${lib.escapeShellArg "${toolRoot}/bin/${command}"} "$@"
      ''
    )
  ) toolRows;
  launchers = lib.concatMapAttrs (
    package: row:
    lib.mapAttrs (
      _: line:
      let
        words = lib.splitString " " line;
        environment = "${toolRoot}/tools/${normalize package}";
      in
      {
        inherit environment;
        entry = "${environment}/bin/${lib.head words}";
        args = lib.tail words;
      }
    ) (row.launchers or { })
  ) toolRows;
  launcherCommands = lib.mapAttrs (
    name: launcher:
    pkgs.writeShellScriptBin name ''
      VIRTUAL_ENV=${lib.escapeShellArg launcher.environment} exec ${lib.escapeShellArg launcher.entry} ${lib.escapeShellArgs launcher.args} "$@"
    ''
  ) launchers;
  specHash =
    package: row:
    builtins.hashString "sha256" (
      builtins.toJSON {
        inherit package row;
        uvVersion = pkgs.local.uv.version;
      }
    );
  manifest =
    toolRows
    |> lib.mapAttrsToList (
      package: row:
      let
        entries =
          map (command: "${toolRoot}/bin/${command}") row.commands
          ++ lib.mapAttrsToList (name: _: launchers.${name}.entry) (row.launchers or { });
      in
      lib.concatStringsSep "|" [
        (normalize package)
        (specHash package row)
        (requirement package row)
        (row.python or "")
        (lib.concatStringsSep "," (row.withPackages or [ ]))
        (lib.concatStringsSep ":" entries)
      ]
    )
    |> lib.concatLines
    |> pkgs.writeText "uv-tools.table";
  toolNames = map normalize (lib.attrNames toolRows);
  toolEnv = "export UV_TOOL_DIR=${lib.escapeShellArg "${toolRoot}/tools"} UV_TOOL_BIN_DIR=${lib.escapeShellArg "${toolRoot}/bin"} UV_LINK_MODE=clone";
in
{
  xdg.configFile."uv/.python-version".text = "3.13\n";

  home = {
    packages = lib.attrValues commands ++ lib.attrValues launcherCommands;
    extraActivationPath = [ config.programs.git.package ];
    activation = {
      uvTools = lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
        (
          ${toolEnv}
          running=0 failed=0
          entries_ok() {
            local e
            local -a es=()
            IFS=: read -ra es <<<"$1"
            for e in "''${es[@]}"; do [[ -x $e ]] || return 1; done
          }
          install_tool() {
            local stamp=$1 hash=$2 req=$3 py=$4 deps=$5 entries=$6 dep error cause
            local -a args=() dep_list=()
            [[ -z $py ]] || args+=(--python "$py")
            if [[ -n $deps ]]; then
              IFS=, read -ra dep_list <<<"$deps"
              for dep in "''${dep_list[@]}"; do args+=(--with "$dep"); done
            fi
            if ! error=''${ run ${uv} tool install -q "''${args[@]}" "$req" 2>&1; }; then
              cause="''${error##*$'\n'}"
              echo "uv-tools failed: $req | ''${cause#"''${cause%%[! ]*}"}" >&2
              return 1
            fi
            if [[ ! -v DRY_RUN ]]; then
              entries_ok "$entries" || { echo "uv-tools failed: $req | entrypoint missing" >&2; return 1; }
              printf '%s\n' "$hash" >"$stamp"
            fi
          }
          while IFS='|' read -r norm hash req py deps entries; do
            stamp="$UV_TOOL_DIR/$norm/.spec-hash"
            cur=""
            [[ ! -f $stamp ]] || IFS= read -r cur <"$stamp" || true
            if [[ $cur != "$hash" ]] || ! entries_ok "$entries"; then
              (( running < 6 )) || { wait -n || failed=1; (( --running || 1 )); }
              install_tool "$stamp" "$hash" "$req" "$py" "$deps" "$entries" &
              (( ++running ))
            fi
          done <${manifest}
          while (( running > 0 )); do
            wait -n || failed=1
            (( --running || 1 ))
          done
          (( failed == 0 ))
        )
      '';
      uvToolsPrune = lib.hm.dag.entryAfter [ "linkGeneration" "uvTools" ] ''
        (
          shopt -s nullglob
          ${toolEnv}
          declare -A keep=(${
            toolNames |> map (name: "[${lib.escapeShellArg name}]=1") |> lib.concatStringsSep " "
          })
          for environment in "$UV_TOOL_DIR"/*/; do
            name=''${environment%/}
            name=''${name##*/}
            [[ -n ''${keep[$name]-} ]] || run ${uv} tool uninstall -q "$name" || echo "uv-tools failed: $name | uninstall" >&2
          done
        )
      '';
    };
  };
}
