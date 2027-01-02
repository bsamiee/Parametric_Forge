{ config, packageFor, ... }:
let
  inherit (config.local.manifest) pins;
in
{
  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { lib, ... }:
    {
      system.activationScripts.postActivation.text = lib.mkBefore ''
        set +e
        trap '[[ ''${ trap -P EXIT; } ]] || trap "exit 1" EXIT' ERR
      '';
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) activationStampDir activationStamps initialFiles;

      # --- [STAMP_GATE] -----------------------------------------------------------------

      wrapStamp =
        name:
        {
          key,
          paths,
          existPaths,
        }:
        body:
        let
          stamp = lib.escapeShellArg "${activationStampDir}/${name}.stamp";
          files = lib.optionalString (
            paths != [ ]
          ) "\${| _stamp '%d:%i:%Y:%Z:%s' ${lib.escapeShellArgs paths}; }";
          exists = lib.optionalString (
            existPaths != [ ]
          ) "\${| _stamp %n ${lib.escapeShellArgs existPaths}; }";
          sig = ''"${builtins.hashString "sha256" key}${files}${exists}"'';
        in
        ''
          [[ -z ''${_force_activation-} && -f ${stamp} && $(<${stamp}) == ${sig} ]] || {
            _stamp_write=1
            [[ -v DRY_RUN ]] || rm -f -- ${stamp}
            ${body}
            (( ! _stamp_write )) || [[ -v DRY_RUN ]] || { mkdir -p ${lib.escapeShellArg activationStampDir} && printf '%s' ${sig} >${stamp}; }
          }
        '';

      # --- [ENTRY_ISOLATION] ------------------------------------------------------------

      isolate = name: body: ''
        set +e
        (
          set -e
          ${body}
        )
        _entryStatus=$?
        set -e
        (( ! _entryStatus )) || failedActivations+=(${lib.escapeShellArg name})
      '';

    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local = {
        activationStampDir = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "${config.xdg.stateHome}/activation";
          description = "Directory of activation stamps; Home Manager prunes the stamps at its top level, and system activations keep theirs in subdirectories.";
        };
        activationBypass = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "${activationStampDir}/system/force";
        };
        activationForced = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default =
            let
              bypass = lib.escapeShellArg config.local.activationBypass;
            in
            ''{ [[ -s ${bypass} ]] && kill -0 "$(<${bypass})" 2>/dev/null; }'';
          description = "Bash test that passes while a forced switch runs.";
        };
        activationStamps = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                paths = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
                existPaths = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "Paths whose existence alone (not mtime/size) gates rerun, for runtime-mutated files.";
                };
                key = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                  description = "Desired state whose changes rerun activation. Defaults to the activation script.";
                };
              };
            }
          );
          default = { };
        };
        initialFiles = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                target = lib.mkOption { type = lib.types.str; };
                source = lib.mkOption { type = lib.types.path; };
              };
            }
          );
          default = { };
        };
      };
      options.home.activation = lib.mkOption {
        apply =
          entries:
          let
            required =
              lib.genericClosure {
                startSet = [ { key = "linkGeneration"; } ];
                operator =
                  { key }:
                  entries.${key}.after
                  ++ lib.attrNames (lib.filterAttrs (_: entry: lib.elem key entry.before) entries)
                  |> lib.filter (lib.flip lib.hasAttr entries)
                  |> map (name: {
                    key = name;
                  });
              }
              |> map (node: node.key);
          in
          lib.mapAttrs (
            name: entry:
            let
              stamped =
                if activationStamps ? ${name} then
                  wrapStamp name {
                    key = lib.defaultTo entry.data activationStamps.${name}.key;
                    inherit (activationStamps.${name}) paths existPaths;
                  } entry.data
                else
                  entry.data;
            in
            entry // { data = if lib.elem name required then stamped else isolate name stamped; }
          ) entries
          // {
            reportActivationFailures = lib.hm.dag.entryAfter (lib.attrNames entries) ''
              [[ ! -v failedActivations ]] || {
                printf 'error: failed activation entries: %s\n' "''${failedActivations[*]}" >&2
                exit 1
              }
            '';
          };
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {
        pkgFor = packageFor pkgs;

        unpackDebugpy =
          name:
          let
            pin = pins.${name};
          in
          pkgs.runCommandLocal "${name}-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
            unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
          '';
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      config.local.activationStamps = lib.mapAttrs (_: file: {
        key = lib.mkDefault file.target;
        existPaths = [ file.target ];
      }) initialFiles;

      config.home.activation = {
        initStampHelpers =
          lib.hm.dag.entryBefore ([ "checkFilesChanged" ] ++ lib.attrNames activationStamps)
            ''
              unset _force_activation
              ! ${config.local.activationForced} || _force_activation=1
              _stamp() { REPLY=''${ ${lib.getExe' pkgs.coreutils "stat"} -L --printf "$1\n" -- "''${@:2}" 2>/dev/null; } || (( $? == 1 )); }
            '';
        pruneActivationStamps = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          [[ -v DRY_RUN || ! -d ${lib.escapeShellArg activationStampDir} ]] ||
            find ${lib.escapeShellArg activationStampDir} -mindepth 1 -maxdepth 1 \( -type d -empty -o -type f ${
              lib.concatMapStringsSep " " (n: "! -name ${lib.escapeShellArg "${n}.stamp"}") (
                lib.attrNames activationStamps
              )
            } \) -delete
        '';
      }
      // lib.mapAttrs (
        _: file:
        let
          target = lib.escapeShellArg file.target;
        in
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          [[ -e ${target} || -L ${target} ]] || run install -Dm600 -T -- ${lib.escapeShellArg file.source} ${target}
        ''
      ) initialFiles;

      # --- [HOME_MANAGER] ---------------------------------------------------------------

      config.manual.manpages.enable = false;
      config.news.display = "silent";
    };
}
