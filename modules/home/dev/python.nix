{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;

      # --- [TOOL_ROWS] ------------------------------------------------------------------
      headlessTools = [
        "mcp-proxy-for-aws-cli"
        "trafilatura"
      ];
      toolRows =
        if host.isDarwin then
          manifest.extensions.uv-tools.rows
        else
          lib.filterAttrs (name: _: lib.elem name headlessTools) manifest.extensions.uv-tools.rows;
      toolRoot = "${config.xdg.dataHome}/uv-tools";
      uv = lib.getExe config.programs.uv.package;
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

      # --- [BIN_LINKS] ------------------------------------------------------------------
      commandList = toolRows |> lib.attrValues |> lib.concatMap (row: row.commands);
      uvToolBins = pkgs.runCommandLocal "uv-tool-bins" { } ''
        mkdir -p "$out"
        ${
          commandList
          |> map (cmd: ''ln -s ${lib.escapeShellArg "${toolRoot}/bin/${cmd}"} "$out/${cmd}"'')
          |> lib.concatLines
        }
      '';

      # --- [LAUNCHERS] ------------------------------------------------------------------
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
      uvToolLaunchers =
        pkgs.runCommandLocal "uv-tool-launchers" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            mkdir -p "$out/bin"
            # Wrapped uv tool binaries live out-of-store under $XDG_DATA_HOME/uv-tools.
            assertExecutable() { :; }
            ${lib.concatMapAttrsStringSep "\n" (
              name: launcher:
              let
                argFlags = lib.concatMapStringsSep " " (arg: "--add-flag ${lib.escapeShellArg arg}") launcher.args;
              in
              ''makeBinaryWrapper ${lib.escapeShellArg launcher.entry} "$out/bin/${name}" --set VIRTUAL_ENV ${lib.escapeShellArg launcher.environment} ${argFlags}''
            ) launchers}
          '';

      # --- [TOOLS_TABLE] ----------------------------------------------------------------
      specHash =
        package: row: { inherit package row; } |> builtins.toJSON |> builtins.hashString "sha256";
      toolsTable =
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
      toolNames = toolRows |> lib.attrNames |> map normalize;
      toolEnv = "export UV_TOOL_DIR=${lib.escapeShellArg "${toolRoot}/tools"} UV_TOOL_BIN_DIR=${lib.escapeShellArg "${toolRoot}/bin"} UV_LINK_MODE=clone";
    in
    {
      # --- [UV] -------------------------------------------------------------------------
      # Omit uv default prerelease = "if-necessary-or-explicit"; repos opt into "allow" per pyproject.toml.
      programs.uv = {
        enable = true;
        settings.link-mode = "clone";
      };

      xdg.configFile."uv/.python-version".text = "3.13\n";

      home = {
        # --- [PACKAGES_AND_BINS] --------------------------------------------------------
        packages = [
          pkgs.python315
          pkgs.ruff
          pkgs.ty
        ]
        ++ lib.optional (launchers != { }) uvToolLaunchers;
        file = lib.genAttrs' commandList (
          cmd: lib.nameValuePair ".local/bin/${cmd}" { source = "${uvToolBins}/${cmd}"; }
        );

        # --- [ACTIVATION] ---------------------------------------------------------------
        extraActivationPath = [ config.programs.git.package ];
        activation = {
          uvTools = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
            (
              ${toolEnv}
              running=0 failed=0 changed=0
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
                  changed=1
                fi
              done <${toolsTable}
              while (( running > 0 )); do
                wait -n || failed=1
                (( --running || 1 ))
              done
              if (( changed && failed == 0 )); then
                run ${uv} cache prune --ci || echo "uv-tools: cache prune failed" >&2
              fi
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
              pruned=0
              for environment in "$UV_TOOL_DIR"/*/; do
                name=''${environment%/}
                name=''${name##*/}
                if [[ -z ''${keep[$name]-} ]]; then
                  run ${uv} tool uninstall -q "$name" && pruned=1 || echo "uv-tools failed: $name | uninstall" >&2
                fi
              done
              if (( pruned )); then
                run ${uv} cache prune --ci || echo "uv-tools: cache prune failed" >&2
              fi
            )
          '';
        };
      };
    };
}
