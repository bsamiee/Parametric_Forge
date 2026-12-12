{ config, ... }:
let
  inherit (config.local.manifest) pins;

  # --- [STAMPS] -------------------------------------------------------------------------

  stampStatInit = ''
    enable -f stat stat
    # shellcheck disable=SC2329
    _stamp_stat() {
      local _out=$1 _p
      local -A _st=()
      shift
      for _p; do
        if stat -A _st -- "$_p" 2>/dev/null; then
          _out+="|''${_st[device]}:''${_st[inode]}:''${_st[mtime]}:''${_st[ctime]}:''${_st[size]}"
        else
          _out+="|-"
        fi
      done
      REPLY=$_out
    }
  '';
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit stampStatInit; };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      stampDir = "${config.xdg.stateHome}/activation";

      # --- [STAMP_GATE] -----------------------------------------------------------------

      wrapStamp =
        {
          relName,
          paths,
          key,
          body,
        }:
        let
          stampFile = "${stampDir}/${relName}.stamp";
          stamp = lib.escapeShellArg stampFile;
          hashArg = lib.escapeShellArg (builtins.hashString "sha256" key);
          pathArgs = lib.concatStringsSep " " paths;
        in
        ''
          _stamp_ng=0
          shopt -q nullglob || { _stamp_ng=1; shopt -s nullglob; }
          _sig=''${| _stamp_stat ${hashArg} ${pathArgs}; }
          _prev=""
          [[ ! -f ${stamp} ]] || IFS= read -r _prev <${stamp} || :
          if [[ $_prev != "$_sig" ]]; then
            _stamp_write=1
            ${body}
            if (( _stamp_write )) && [[ ! -v DRY_RUN ]]; then
              [[ -d ${lib.escapeShellArg (dirOf stampFile)} ]] || mkdir -p ${lib.escapeShellArg (dirOf stampFile)}
              printf '%s\n' "''${| _stamp_stat ${hashArg} ${pathArgs}; }" >${stamp}
            fi
          fi
          (( !_stamp_ng )) || shopt -u nullglob
        '';

      # --- [JSON_PATCHES] ---------------------------------------------------------------

      mkJsonPatch =
        name: cfg:
        let
          fileArg = lib.escapeShellArg cfg.file;
          pathJson = lib.escapeShellArg (builtins.toJSON cfg.path);
          patchJson = lib.escapeShellArg (builtins.toJSON cfg.patch);
          jqBin = lib.getExe pkgs.jq;
          pgrepBin =
            if pkgs.stdenv.hostPlatform.isDarwin then "/usr/bin/pgrep" else lib.getExe' pkgs.procps "pgrep";
          jqBase = "${jqBin} ${cfg.indent} --argjson path ${pathJson} --argjson patch ${patchJson}";
          jqCreate = "${jqBase} -n ${
            lib.escapeShellArg (if cfg.expr != null then "({} | (${cfg.expr}))" else "setpath($path; $patch)")
          }";
          jqMerge =
            if cfg.expr != null then
              ''
                select(length == 1) | .[0] | objects
                | . as $orig | (${cfg.expr}) | select(. != $orig)
              ''
            else
              ''
                select(length == 1) | .[0] | objects
                | ((getpath($path) // {}) | objects) as $old | select($old + $patch != $old) | setpath($path; $old + $patch)
              '';
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] (wrapStamp {
          relName = "json/${name}";
          paths = [ fileArg ];
          key = builtins.toJSON cfg;
          body = ''
            enable -f mktemp mktemp 2>/dev/null || :
            enable -f rm rm 2>/dev/null || :
            enable -f chmod chmod 2>/dev/null || :
            _patch_json() {
              local _file=${fileArg} _tmp="" _current _merged _jq_rc=0
              trap 'rm -f -- "''${_tmp:-}"; trap - RETURN' RETURN
              ${lib.optionalString (cfg.exe != null) ''
                if ${pgrepBin} -qx ${lib.escapeShellArg cfg.exe}; then
                  _stamp_write=0
                  return 0
                fi
              ''}
              if [[ ! -f $_file ]]; then
                ${
                  if cfg.create then
                    ''
                      if [[ -v DRY_RUN ]]; then
                        printf 'create %s\n' "$_file"
                        return 0
                      fi
                      [[ -d ''${_file%/*} ]] || install -d -m ${lib.escapeShellArg cfg.dirMode} -- "''${_file%/*}"
                      _tmp=''${ mktemp "$_file.XXXXXX"; }
                      ${jqCreate} >"$_tmp" || { rm -f -- "$_tmp"; return 1; }
                      ${lib.optionalString (
                        cfg.mode != null
                      ) ''chmod -- ${lib.escapeShellArg cfg.mode} "$_tmp" || { rm -f -- "$_tmp"; return 1; }''}
                      mv -f -- "$_tmp" "$_file" || { rm -f -- "$_tmp"; return 1; }
                    ''
                  else
                    ''
                      _stamp_write=0
                    ''
                }
                return 0
              fi
              if [[ ! -s $_file || ! -w $_file || -L $_file ]]; then
                _stamp_write=0
                return 0
              fi
              _current=$(<"$_file")
              _merged=''${ ${jqBase} -es ${lib.escapeShellArg jqMerge} <<<"$_current"; } || _jq_rc=$?
              if (( _jq_rc == 4 )); then
                return 0
              elif (( _jq_rc != 0 )); then
                printf 'jsonPatch-%s: jq failed (%d) on %s\n' ${lib.escapeShellArg name} "$_jq_rc" "$_file" >&2
                _stamp_write=0
                return "$_jq_rc"
              fi
              if [[ -v DRY_RUN ]]; then
                printf 'update %s\n' "$_file"
                return 0
              fi
              _tmp=''${ mktemp "$_file.XXXXXX"; }
              printf '%s\n' "$_merged" >"$_tmp" || { rm -f -- "$_tmp"; return 1; }
              ${
                if cfg.mode != null then
                  ''chmod -- ${lib.escapeShellArg cfg.mode} "$_tmp" || { rm -f -- "$_tmp"; return 1; }''
                else
                  ''
                    local -A _st=()
                    if stat -A _st -- "$_file" 2>/dev/null; then
                      chmod -- "''${_st[perms]}" "$_tmp" || { rm -f -- "$_tmp"; return 1; }
                    fi
                  ''
              }
              if [[ $(<"$_file") == "$_current" ]]${
                lib.optionalString (cfg.exe != null) " && ! ${pgrepBin} -qx ${lib.escapeShellArg cfg.exe}"
              }; then
                mv -f -- "$_tmp" "$_file" || { rm -f -- "$_tmp"; return 1; }
              else
                rm -f -- "$_tmp"
                _stamp_write=0
              fi
            }
            _patch_json
            unset -f _patch_json
          '';
        });
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options = {
        local = {
          activationStamps = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  paths = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                  };
                  extraKey = lib.mkOption {
                    type = lib.types.str;
                    default = "";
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
                  exe = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  create = lib.mkOption {
                    type = lib.types.bool;
                    default = false;
                  };
                  mode = lib.mkOption {
                    type = lib.types.nullOr (lib.types.strMatching "[0-7]{3,4}");
                    default = null;
                  };
                  dirMode = lib.mkOption {
                    type = lib.types.strMatching "[0-7]{3,4}";
                    default = "700";
                  };
                  path = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                  };
                  indent = lib.mkOption {
                    type = lib.types.str;
                    default = "--indent 2";
                  };
                  expr = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  patch = lib.mkOption { type = lib.types.anything; };
                };
              }
            );
            default = { };
          };
        };

        home.activation = lib.mkOption {
          apply = lib.mapAttrs (
            name: entry:
            if config.local.activationStamps ? ${name} then
              let
                gate = config.local.activationStamps.${name};
              in
              entry
              // {
                after = lib.unique ((entry.after or [ ]) ++ [ "stampStatInit" ]);
                data = wrapStamp {
                  relName = name;
                  inherit (gate) paths;
                  key = "${entry.data}\n${gate.extraKey}";
                  body = entry.data;
                };
              }
            else
              entry
          );
        };
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {

        # --- [PACKAGE_SELECTION]

        pkgFor =
          name:
          if
            (pkgs.local or { }) ? ${name} && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name}
          then
            pkgs.local.${name}
          else
            pkgs.${name};

        # --- [DEBUGPY]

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

      config.home.activation = {
        stampStatInit = lib.hm.dag.entryBefore [ "writeBoundary" ] stampStatInit;

        pruneActivationStamps = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ ! -v DRY_RUN ]]; then
            (
              shopt -s array_expand_once nullglob
              enable -f rm rm 2>/dev/null || :
              stamp_dir=${lib.escapeShellArg stampDir}
              declare -A _keep=(${
                (
                  lib.attrNames config.local.activationStamps
                  ++ map (n: "json/${n}") (lib.attrNames config.local.jsonPatches)
                )
                |> map (k: "[${lib.escapeShellArg k}]=1")
                |> lib.concatStringsSep " "
              })
              for _f in "$stamp_dir"/*.stamp "$stamp_dir"/json/*.stamp; do
                _rel=''${_f#"$stamp_dir/"}
                _rel=''${_rel%.stamp}
                [[ -v _keep[$_rel] ]] || rm -f -- "$_f"
              done
              rm -f -- ${
                lib.escapeShellArgs [
                  "${config.xdg.stateHome}/adobe-developer-prefs.stamp"
                  "${config.xdg.stateHome}/acrobat-jsprefs.stamp"
                  "${config.xdg.stateHome}/parallels-server.stamp"
                  "${config.xdg.stateHome}/doppler/scopes.stamp"
                ]
              }
              rmdir ${lib.escapeShellArg "${config.xdg.stateHome}/doppler"} 2>/dev/null || :
              ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
                rm -rf -- ${lib.escapeShellArg "${config.home.homeDirectory}/Library/Fonts/HomeManager"}
              ''}
            )
          fi
        '';
      }
      // lib.mapAttrs' (
        name: cfg: lib.nameValuePair "jsonPatch-${name}" (mkJsonPatch name cfg)
      ) config.local.jsonPatches;

      # --- [HOME_MANAGER] ---------------------------------------------------------------

      config.manual.manpages.enable = false;
      config.news.display = "silent";
    };
}
