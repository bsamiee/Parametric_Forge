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

      # --- [RUNTIME] --------------------------------------------------------------------
      pythonPin = "3.13";
      toolRoot = "${config.xdg.dataHome}/uv-tools";
      toolEnv = {
        UV_TOOL_DIR = "${toolRoot}/tools";
        UV_TOOL_BIN_DIR = "${toolRoot}/bin";
      };
      uv = lib.getExe config.programs.uv.package;

      # --- [TOOL_ROWS] ------------------------------------------------------------------
      headlessTools = [
        "mcp-proxy-for-aws-cli"
        "trafilatura"
      ];
      toolRows = lib.filterAttrs (
        name: _: host.isDarwin || lib.elem name headlessTools
      ) manifest.extensions.uv-tools.rows;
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
          |> map (cmd: ''ln -s ${lib.escapeShellArg "${toolEnv.UV_TOOL_BIN_DIR}/${cmd}"} "$out/${cmd}"'')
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
            environment = "${toolEnv.UV_TOOL_DIR}/${normalize package}";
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
            ${lib.concatMapAttrsStringSep "\n" (name: launcher: ''
              makeBinaryWrapper ${lib.escapeShellArg launcher.entry} "$out/bin/${name}" ${
                lib.escapeShellArgs (
                  [
                    "--set"
                    "VIRTUAL_ENV"
                    launcher.environment
                  ]
                  ++ lib.concatMap (arg: [
                    "--add-flag"
                    arg
                  ]) launcher.args
                )
              }
            '') launchers}
          '';

      # --- [INSTALLER] ------------------------------------------------------------------
      uvToolInstall = pkgs.writeShellApplication {
        name = "uv-tool-install";
        runtimeInputs = [
          config.programs.uv.package
          config.programs.git.package
        ];
        runtimeEnv = toolEnv;
        text = ''
          name=$1 hash=$2 requirement=$3
          IFS=, read -ra deps <<<"$4"
          IFS=: read -ra entries <<<"$5"
          stamp=$UV_TOOL_DIR/$name/.spec-hash
          installed() {
            for entry in "''${entries[@]}"; do [[ -x $entry ]] || return 1; done
          }
          [[ -f $stamp && $(<"$stamp") == "$hash" ]] && installed && exit 0
          if ! error=''${ uv tool install -q --force "''${deps[@]/#/--with=}" "$requirement" 2>&1; }; then
            cause=''${error##*$'\n'}
            echo "uv-tools failed: $requirement | ''${cause#"''${cause%%[! ]*}"}" >&2
            exit 1
          fi
          installed || { echo "uv-tools failed: $requirement | entrypoint missing" >&2; exit 1; }
          printf '%s\n' "$hash" >"$stamp"
        '';
      };
      toolsTable =
        toolRows
        |> lib.concatMapAttrsStringSep "" (
          package: row: ''
            ${normalize package}
            ${builtins.hashString "sha256" (builtins.toJSON { inherit package row pythonPin; })}
            ${requirement package row}
            ${lib.concatStringsSep "," (row.withPackages or [ ])}
            ${lib.concatStringsSep ":" (
              map (command: "${toolEnv.UV_TOOL_BIN_DIR}/${command}") row.commands
              ++ lib.mapAttrsToList (name: _: launchers.${name}.entry) (row.launchers or { })
            )}
          ''
        )
        |> pkgs.writeText "uv-tools.table";
    in
    {
      programs.uv.enable = true;

      xdg.configFile."uv/.python-version".text = "${pythonPin}\n";

      home = {
        # --- [PACKAGES] -----------------------------------------------------------------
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
        activation.uvTools = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          run xargs -d '\n' -n 5 -P 6 ${lib.getExe uvToolInstall} <${toolsTable}
          (
            shopt -s nullglob
            export UV_TOOL_DIR=${lib.escapeShellArg toolEnv.UV_TOOL_DIR} UV_TOOL_BIN_DIR=${lib.escapeShellArg toolEnv.UV_TOOL_BIN_DIR}
            declare -A keep=(${
              toolRows
              |> lib.attrNames
              |> map (name: "[${normalize name}]=1")
              |> lib.concatStringsSep " "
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
