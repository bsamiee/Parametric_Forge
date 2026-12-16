{ config, packageFor, ... }:
let
  inherit (config.local.manifest) pins;
in
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) activationStamps initialFiles;
      stampDir = "${config.xdg.stateHome}/activation";

      # --- [STAMP_GATE] -----------------------------------------------------------------

      # Stamp gate reruns an entry when its key, watched path metadata, or file existence changes (zero stat forks via Bash 5.3 loadable)
      wrapStamp =
        name:
        {
          key,
          paths,
          existPaths,
        }:
        body:
        let
          stamp = lib.escapeShellArg "${stampDir}/${name}.stamp";
          files = lib.optionalString (paths != [ ]) "\${| _stamp_paths ${lib.escapeShellArgs paths}; }";
          exists = lib.optionalString (
            existPaths != [ ]
          ) "\${| _stamp_exists ${lib.escapeShellArgs existPaths}; }";
        in
        ''
          _sig="${builtins.hashString "sha256" key}${files}${exists}"
          [[ -f ${stamp} && $(<${stamp}) == "$_sig" ]] || {
            _stamp_write=1
            ${body}
            (( ! _stamp_write )) || [[ -v DRY_RUN ]] || { mkdir -p ${lib.escapeShellArg stampDir} && printf '%s' "$_sig" >${stamp}; }
          }
        '';

      # --- [ENTRY_ISOLATION] ------------------------------------------------------------

      # Redeploy finds failed entries by this label in the activation output
      failureLabel = "failed activation entries";

      # Subshell keeps errexit for the entry while its failure leaves the run going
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
                existing = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                  description = "Other configuration paths that take precedence over initialization.";
                };
              };
            }
          );
          default = { };
        };
      };
      # Entries linkGeneration waits on stop the run, and every other failed entry keeps the switch and appears in the line the last entry prints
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
              [[ ! -v failedActivations ]] || printf 'error: ${failureLabel}: %s\n' "''${failedActivations[*]}" >&2
            '';
          };
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {
        activationStampDir = stampDir;
        activationFailureLabel = failureLabel;

        pkgFor = packageFor pkgs;

        # pydevd's compiled tracer cannot load from a zip, so embedded interpreters import an unpacked wheel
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

      # Stamp seeds by destination so deleting one remains a user choice. Home Manager reconciles live LaunchAgents.
      config.local.activationStamps = lib.mapAttrs (_: file: {
        key = lib.mkDefault file.target;
      }) initialFiles;

      config.home.activation = {
        initStampHelpers = lib.hm.dag.entryBefore [ "checkFilesChanged" ] ''
          enable stat
          _stamp_paths() {
            local p _out=""
            local -A _st=()
            for p; do
              if stat -A _st "$p" 2>/dev/null; then
                _out+="''${_st[device]}:''${_st[inode]}:''${_st[mtime]}:''${_st[ctime]}:''${_st[size]}"$'\n'
              fi
            done
            REPLY=$_out
          }
          _stamp_exists() {
            local p _out=""
            for p; do
              [[ -e $p ]] && _out+=1 || _out+=0
            done
            REPLY=$_out
          }
        '';
        pruneActivationStamps = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          [[ -v DRY_RUN || ! -d ${lib.escapeShellArg stampDir} ]] ||
            find ${lib.escapeShellArg stampDir} -mindepth 1 -depth \( -type d -empty -o -type f ${
              lib.concatMapStringsSep " " (n: "! -name ${lib.escapeShellArg "${n}.stamp"}") (
                lib.attrNames activationStamps
              )
            } \) -delete
        '';
      }
      // lib.mapAttrs (
        _: file:
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          [[ ${
            lib.concatMapStringsSep " || " (p: "-e ${p} || -L ${p}") (
              map lib.escapeShellArg ([ file.target ] ++ file.existing)
            )
          } ]] || run install -Dm600 -T -- ${lib.escapeShellArg file.source} ${lib.escapeShellArg file.target}
        ''
      ) initialFiles;

      # --- [HOME_MANAGER] ---------------------------------------------------------------

      config.manual.manpages.enable = false;
      config.news.display = "silent";
    };
}
