{ config, ... }:
let
  inherit (config.local.manifest) pins;

  # --- [STAMPS] -------------------------------------------------------------------------

  stampStatInit = ''
    # shellcheck disable=SC2329
    _stamp_stat() {
      local _out=$1 _p
      local -A _st=()
      shift
      # nix-darwin calls GNU stat between these probes.
      enable stat 2>/dev/null || enable -f stat stat
      for _p; do
        if stat -A _st -- "$_p" 2>/dev/null; then
          _out+="|''${_st[device]}:''${_st[inode]}:''${_st[mtime]}:''${_st[ctime]}:''${_st[size]}"
        else
          _out+="|-"
        fi
      done
      enable -n stat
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
          directory = lib.escapeShellArg (dirOf stampFile);
          hash = builtins.hashString "sha256" key;
          signature =
            if paths == [ ] then hash else "\${| _stamp_stat ${hash} ${lib.concatStringsSep " " paths}; }";
        in
        lib.optionalString (paths != [ ]) ''
          _stamp_ng=0
          shopt -q nullglob || { _stamp_ng=1; shopt -s nullglob; }
        ''
        + ''
          _sig=${signature}
          _prev=""
          [[ ! -f ${stamp} ]] || IFS= read -r _prev <${stamp} || :
          if [[ $_prev != "$_sig" ]]; then
            _stamp_write=1
            ${body}
            if (( _stamp_write )) && [[ ! -v DRY_RUN ]]; then
              [[ -d ${directory} ]] || mkdir -p ${directory}
              printf '%s\n' "${signature}" >${stamp}
            fi
          fi
        ''
        + lib.optionalString (paths != [ ]) ''
          (( !_stamp_ng )) || shopt -u nullglob
        '';

      # --- [INITIAL_FILES] --------------------------------------------------------------

      # Link a complete, writable file once. Existing files and symlinks belong to the user.
      seed = pkgs.writeShellApplication {
        name = "initialize-preference";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          target=$1
          umask 077
          mkdir -p -- "''${target%/*}"
          tmp=''${ mktemp -- "$target.XXXXXX"; }
          trap 'rm -f -- "$tmp"' EXIT
          cat -- "$2" >"$tmp"
          ln -T -- "$tmp" "$target" || [[ -e $target || -L $target ]]
        '';
      };

      seedPreference =
        _:
        {
          target,
          source,
          existing,
        }:
        let
          absent = lib.concatMapStringsSep " && " (p: "! -e ${p} && ! -L ${p}") (
            map lib.escapeShellArg ([ target ] ++ existing)
          );
        in
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if [[ ${absent} ]]; then
            run ${lib.getExe seed} ${
              lib.escapeShellArgs [
                target
                source
              ]
            }
          fi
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
          copyMetadata = if pkgs.stdenv.hostPlatform.isDarwin then "/bin/cp -p" else "cp --preserve=all";
          jqPatch =
            if cfg.expr != null then
              cfg.expr
            else
              ''
                (getpath($path) | objects // (nulls | {}) // error("expected an object at the patch path")) as $target
                | setpath($path; $target + $patch)
              '';
          jqApply = lib.escapeShellArg ''
            def one($why): (select(length == 1 and (.[0] | type == "object")) // error($why))[0];
            one("expected one JSON object") as $original
            | $original | [(${jqPatch})] | one("patch must produce one JSON object")
            | select($creating or . != $original) // null
          '';
          appRunning = lib.optionalString (cfg.exe != null) "${pgrepBin} -qx ${lib.escapeShellArg cfg.exe}";
          body = ''
            _patch_json() (
              local file=${fileArg} creating=false before original="" result rc=0 tmp
              _patch_source_unchanged() {
                local current=""
                [[ -f $file && ! -L $file && $before == "''${| _stamp_stat "" "$file"; }" ]] \
                  && ! IFS= read -r -d "" current <"$file" && [[ $current == "$original" ]]
              }
              ${lib.optionalString (cfg.exe != null) "if ${appRunning}; then return 75; fi"}
              [[ ! -L $file ]] || return 75
              if [[ -f $file && -s $file && -r $file && -w $file ]]; then
                before=''${| _stamp_stat "" "$file"; }
                if IFS= read -r -d "" original <"$file"; then
                  printf 'jsonPatch-%s: embedded NUL in %s\n' ${lib.escapeShellArg name} "$file" >&2
                  return 1
                fi
              ${lib.optionalString cfg.create ''
                elif [[ ! -e $file ]]; then
                  original='{}'
                  creating=true
              ''}
              else
                return 75
              fi

              result=''${ ${jqBin} ${cfg.indent} -s --argjson path ${pathJson} --argjson patch ${patchJson} \
                --argjson creating "$creating" ${jqApply} <<<"$original"; } || rc=$?

              [[ $creating == true ]] || _patch_source_unchanged || return 75
              if (( rc )); then
                printf 'jsonPatch-%s: jq failed (%d) on %s\n' ${lib.escapeShellArg name} "$rc" "$file" >&2
                return "$rc"
              fi
              [[ $result != null ]] || return 0
              if [[ -v DRY_RUN ]]; then
                if [[ $creating == true ]]; then printf 'create %s\n' "$file"; else printf 'update %s\n' "$file"; fi
                return 0
              fi

              if [[ ! -d ''${file%/*} ]]; then
                install -d -m ${lib.escapeShellArg cfg.dirMode} -- "''${file%/*}" || return
              fi
              tmp=''${ mktemp -- "$file.XXXXXX"; } || return
              trap 'rm -f -- "$tmp"' EXIT
              [[ $creating == true ]] || ${copyMetadata} -- "$file" "$tmp" || return
              printf '%s\n' "$result" >"$tmp" || return
              ${lib.optionalString (
                cfg.mode != null
              ) ''chmod -- ${lib.escapeShellArg cfg.mode} "$tmp" || return''}
              ${lib.optionalString (cfg.exe != null) "if ${appRunning}; then return 75; fi"}
              if [[ $creating == true ]]; then
                if [[ -e $file || -L $file ]]; then return 75; fi
                if ln -T -- "$tmp" "$file"; then return 0; fi
                if [[ -e $file || -L $file ]]; then return 75; fi
                return 1
              fi
              _patch_source_unchanged || return 75
              mv --no-copy -fT -- "$tmp" "$file"
            )
            _patch_rc=0
            _patch_json || _patch_rc=$?
            unset -f _patch_json
            case "$_patch_rc" in
              0) ;;
              75) _stamp_write=0 ;;
              *) exit "$_patch_rc" ;;
            esac
          '';
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] (wrapStamp {
          relName = "json/${name}";
          paths = [ fileArg ];
          key = body;
          inherit body;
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
                  key = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                    description = "Desired state whose changes rerun activation. Defaults to the activation script.";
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
                  key = "${if gate.key == null then entry.data else gate.key}\n${gate.extraKey}";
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

      # Stamp by destination so deleting an initial file remains a user choice.
      config.local.activationStamps = lib.mapAttrs (_: file: {
        key = lib.mkDefault file.target;
      }) config.local.initialFiles;

      config.home.activation = {
        stampStatInit = lib.hm.dag.entryBefore [ "writeBoundary" ] stampStatInit;

        pruneActivationStamps = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ ! -v DRY_RUN ]]; then
            (
              shopt -s array_expand_once nullglob
              stamp_dir=${lib.escapeShellArg stampDir}
              obsolete=()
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
                [[ -v _keep[$_rel] ]] || obsolete+=("$_f")
              done
              (( ''${#obsolete[@]} == 0 )) || rm -f -- "''${obsolete[@]}"
            )
          fi
        '';
      }
      // lib.mapAttrs seedPreference config.local.initialFiles
      // lib.mapAttrs' (
        name: cfg: lib.nameValuePair "jsonPatch-${name}" (mkJsonPatch name cfg)
      ) config.local.jsonPatches;

      # --- [HOME_MANAGER] ---------------------------------------------------------------

      config.manual.manpages.enable = false;
      config.news.display = "silent";
    };
}
