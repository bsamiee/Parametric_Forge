{ config, pythonFor, ... }:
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
      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [RUNTIME] --------------------------------------------------------------------

      # Tool lockfiles resolve every Python from the row's upward, so a dependency fork on an unreleased Python fails a pinned install
      toolInstallArgs = [
        "--force"
        "--managed-python"
      ];
      toolEnv = {
        UV_TOOL_DIR = "${config.xdg.dataHome}/uv-tools/tools";
        # All uv entrypoints go here (blender-asset-tracer's `bat`), only declared ones reach PATH
        UV_TOOL_BIN_DIR = "${config.xdg.dataHome}/uv-tools/bin";
      };

      # --- [TOOL_ROWS] ------------------------------------------------------------------

      toolRows = lib.filterAttrs (_: row: isDarwin || row.headless) manifest.tools.uv;
      toolPython = row: row.python or (pythonFor pkgs).pythonVersion;
      pythonPins = lib.unique (map toolPython (lib.attrValues toolRows));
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
          pkgs.coreutils
        ];
        runtimeEnv = toolEnv;
        text = ''
          name=$1 hash=$2 python=$3 requirement=$4
          IFS=, read -ra deps <<<"$5"
          IFS=: read -ra entries <<<"$6"
          environment=$UV_TOOL_DIR/$name
          stamp=$environment/.spec-hash
          installed() {
            local actual expected
            [[ -f $environment/uv-receipt.toml && -x $environment/bin/python ]] || return 1
            for entry in "''${entries[@]}"; do [[ -x $entry ]] || return 1; done
            actual=$(uv python find --no-project --no-python-downloads --resolve-links "$environment/bin/python") || return 1
            expected=$(uv python find --no-project --system --managed-python --no-python-downloads --resolve-links "cpython@$python") || return 1
            [[ $actual == "$expected" ]]
          }
          [[ -f $stamp && $(<"$stamp") == "$hash" ]] && installed && exit 0
          rm -f -- "$stamp"
          if ! error=''${ uv tool install -q ${lib.escapeShellArgs toolInstallArgs} --python "cpython@$python" "''${deps[@]/#/--with=}" "$requirement" 2>&1; }; then
            printf 'uv-tools failed: %s\n%s\n' "$requirement" "$error" >&2
            exit 1
          fi
          installed || { echo "uv-tools failed: $requirement | interpreter, receipt or entrypoint missing" >&2; exit 1; }
          printf '%s\n' "$hash" >"$stamp"
        '';
      };
      toolsTable =
        toolRows
        |> lib.concatMapAttrsStringSep "" (
          package: row:
          let
            python = toolPython row;
          in
          ''
            ${normalize package}
            ${builtins.hashString "sha256" (
              builtins.toJSON {
                inherit
                  package
                  row
                  python
                  toolInstallArgs
                  ;
              }
            )}
            ${python}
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

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks.uv.text =
        lib.optionalString (pythonPins != [ ]) ''
          ${lib.getExe config.programs.uv.package} python upgrade ${lib.escapeShellArgs pythonPins} || status=$?
        ''
        + ''
          ${lib.getExe config.programs.uv.package} cache prune || status=$?
        '';

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (pythonFor pkgs)
        pkgs.ruff
        pkgs.ty
      ]
      ++ lib.optional (launchers != { }) uvToolLaunchers;

      # --- [UV] -------------------------------------------------------------------------

      programs.uv.enable = true;

      # --- [UV_TOOLS] -------------------------------------------------------------------

      home.file = lib.genAttrs' (lib.concatMap (row: row.commands) (lib.attrValues toolRows)) (
        command:
        lib.nameValuePair "${config.xdg.binHome}/${command}" {
          source = config.lib.file.mkOutOfStoreSymlink "${toolEnv.UV_TOOL_BIN_DIR}/${command}";
        }
      );

      home.activation.uvTools = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        run xargs -d '\n' -n 6 -P 6 ${lib.getExe uvToolInstall} <${toolsTable}
        (
          shopt -s nullglob
          ${config.lib.shell.exportAll toolEnv}
          declare -A keep=(${
            toolRows
            |> lib.attrNames
            |> map (name: "[${normalize name}]=1")
            |> lib.concatStringsSep " "
          })
          for environment in "$UV_TOOL_DIR"/*/; do
            name=''${environment%/}
            name=''${name##*/}
            [[ -n ''${keep[$name]-} ]] || run ${lib.getExe config.programs.uv.package} tool uninstall -q "$name" || echo "uv-tools failed: $name | uninstall" >&2
          done
        )
      '';
    };
}
