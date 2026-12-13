{ config, ... }:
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
      inherit (config.local) activationStamps initialFiles jsonPatches;
      stampDir = "${config.xdg.stateHome}/activation";

      # --- [STAMP_GATE] -----------------------------------------------------------------

      # Stamp gate reruns an entry when its key or watched files change, and a body clears _stamp_write to retry
      wrapStamp =
        name:
        { key, paths }:
        body:
        let
          stamp = lib.escapeShellArg "${stampDir}/${name}.stamp";
          files = lib.optionalString (
            paths != [ ]
          ) "\${ stat -Lc %d:%i:%Y:%Z:%s -- ${toString paths} 2>/dev/null || :; }";
        in
        ''
          _sig="${builtins.hashString "sha256" key}${files}"
          if [[ ! -f ${stamp} || $(<${stamp}) != "$_sig" ]]; then
            _stamp_write=1
            ${body}
            (( ! _stamp_write )) || [[ -v DRY_RUN ]] || { mkdir -p ${lib.escapeShellArg stampDir} && printf '%s' "$_sig" >${stamp}; }
          fi
        '';

      # --- [JSON_PATCH] -----------------------------------------------------------------

      # json-patch merges desired values into application-owned JSON and writes only a changed document
      jsonPatch = pkgs.writeShellApplication {
        name = "json-patch";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.jq
        ];
        text = ''
          umask 077
          file=$1 create=$2
          [[ ! -L $file ]] || exit 0
          [[ -s $file ]] || { [[ $create == true && ! -e $file ]] && mkdir -p -- "''${file%/*}" && printf '{}' >"$file"; } || exit 0
          result=''${ jq --argjson path "$3" --argjson patch "$4" ". as \$in | ($5) | select(. != \$in)" "$file"; }
          [[ -n $result ]] || exit 0
          tmp=''${ mktemp -- "$file.XXXXXX"; }
          printf '%s\n' "$result" >"$tmp"
          mv -f -- "$tmp" "$file"
        '';
      };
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
        jsonPatches = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = {
                file = lib.mkOption { type = lib.types.str; };
                create = lib.mkEnableOption "creating the file when absent";
                path = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
                expr = lib.mkOption {
                  type = lib.types.str;
                  default = "setpath($path; (getpath($path) // {}) + $patch)";
                };
                patch = lib.mkOption { type = lib.types.anything; };
              };
            }
          );
          default = { };
        };
      };
      options.home.activation = lib.mkOption {
        apply = lib.mapAttrs (
          name: entry:
          entry
          // lib.optionalAttrs (activationStamps ? ${name}) {
            data = wrapStamp name {
              key = lib.defaultTo entry.data activationStamps.${name}.key;
              inherit (activationStamps.${name}) paths;
            } entry.data;
          }
        );
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {
        activationStampDir = stampDir;

        pkgFor =
          name:
          lib.findFirst (lib.meta.availableOn pkgs.stdenv.hostPlatform) pkgs.${name} (
            lib.optional (pkgs.local ? ${name}) pkgs.local.${name}
          );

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

      # Initial files stamp by destination, so deleting one remains a user choice
      config.local.activationStamps = lib.mapAttrs (_: file: {
        key = lib.mkDefault file.target;
      }) initialFiles;

      config.home.activation = {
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
          if [[ ${
            lib.concatMapStringsSep " && " (p: "! -e ${p} && ! -L ${p}") (
              map lib.escapeShellArg ([ file.target ] ++ file.existing)
            )
          } ]]; then
            run install -Dm600 -T -- ${lib.escapeShellArg file.source} ${lib.escapeShellArg file.target}
          fi
        ''
      ) initialFiles
      // lib.mapAttrs' (
        name: patch:
        lib.nameValuePair "jsonPatch-${name}" (
          lib.hm.dag.entryAfter [ "writeBoundary" ] (
            "run ${lib.getExe jsonPatch} "
            + lib.escapeShellArgs [
              patch.file
              (lib.boolToString patch.create)
              (builtins.toJSON patch.path)
              (builtins.toJSON patch.patch)
              patch.expr
            ]
          )
        )
      ) jsonPatches;

      # --- [HOME_MANAGER] ---------------------------------------------------------------

      config.manual.manpages.enable = false;
      config.news.display = "silent";
    };
}
