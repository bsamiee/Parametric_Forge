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

      # --- [STAMP_GATE] -----------------------------------------------------------------

      withStamp =
        {
          name,
          paths,
          body,
        }:
        let
          stampFile = "${config.xdg.stateHome}/${name}.stamp";
          stamp = lib.escapeShellArg stampFile;
          sig =
            lib.escapeShellArg (builtins.hashString "sha256" body)
            + ''"''${ ${lib.getExe' pkgs.coreutils "stat"} -L --printf '|%d:%i:%y:%z:%s' -- ${lib.concatStringsSep " " paths} 2>/dev/null || true; }"'';
        in
        ''
          _sig=${sig}
          _prev=""
          [[ ! -f ${stamp} ]] || IFS= read -r _prev <${stamp} || true
          if [[ $_prev != "$_sig" ]]; then
            _stamp_write=1
            ${body}
            if (( _stamp_write )) && [[ ! -v DRY_RUN ]]; then
              mkdir -p ${lib.escapeShellArg (dirOf stampFile)}
              printf '%s\n' ${sig} >${stamp}
            fi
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
          jqCreate =
            if cfg.expr != null then
              "${jqBin} ${cfg.indent} -n --argjson path ${pathJson} --argjson patch ${patchJson} ${lib.escapeShellArg "({} | (${cfg.expr}))"}"
            else
              "${jqBin} ${cfg.indent} -n --argjson path ${pathJson} --argjson patch ${patchJson} 'setpath($path; $patch)'";
          jqMerge =
            if cfg.expr != null then
              ''
                select(length == 1) | .[0] | select(type == "object")
                | . as $orig | (${cfg.expr}) | select(. != $orig)
              ''
            else
              ''
                select(length == 1) | .[0] | select(type == "object" and ((getpath($path) // {}) | type) == "object")
                | (getpath($path) // {}) as $old | select($old + $patch != $old) | setpath($path; $old + $patch)
              '';
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] (withStamp {
          name = "activation/json/${name}";
          paths = [ fileArg ];
          body = ''
            enable -f mktemp mktemp 2>/dev/null || :
            enable -f rm rm 2>/dev/null || :
            enable -f chmod chmod 2>/dev/null || :
            _file=${fileArg}
            ${
              lib.optionalString (cfg.exe != null) ''
                if /usr/bin/pgrep -qx ${lib.escapeShellArg cfg.exe}; then
                  _stamp_write=0
                elif
              ''
            }${lib.optionalString (cfg.exe == null) "if"} [[ ! -f $_file ]]; then
              ${
                if cfg.create then
                  ''
                    if [[ -v DRY_RUN ]]; then
                      printf 'create %s\n' "$_file"
                    else
                      [[ -d ''${_file%/*} ]] || install -d -m ${lib.escapeShellArg cfg.dirMode} -- "''${_file%/*}"
                      _tmp=''${ mktemp "$_file.XXXXXX"; }
                      if ${jqCreate} >"$_tmp"; then
                        ${lib.optionalString (cfg.mode != null) ''chmod ${lib.escapeShellArg cfg.mode} -- "$_tmp"''}
                        mv -f -- "$_tmp" "$_file"
                      else
                        rm -f -- "$_tmp"
                        exit 1
                      fi
                    fi
                  ''
                else
                  "_stamp_write=0"
              }
            elif [[ ! -s $_file || ! -w $_file || -L $_file ]]; then
              _stamp_write=0
            else
              _current=$(<"$_file")
              _jq_rc=0
              _merged=''${ ${jqBin} ${cfg.indent} -es --argjson path ${pathJson} --argjson patch ${patchJson} ${lib.escapeShellArg jqMerge} <<<"$_current"; } || _jq_rc=$?
              if (( _jq_rc == 0 )); then
                if [[ -v DRY_RUN ]]; then
                  printf 'update %s\n' "$_file"
                else
                  _tmp=''${ mktemp "$_file.XXXXXX"; }
                  cp -p -- "$_file" "$_tmp"
                  printf '%s\n' "$_merged" >"$_tmp"
                  ${lib.optionalString (cfg.mode != null) ''chmod ${lib.escapeShellArg cfg.mode} -- "$_tmp"''}
                  if [[ $(<"$_file") == "$_current" ]]${
                    lib.optionalString (cfg.exe != null) " && ! /usr/bin/pgrep -qx ${lib.escapeShellArg cfg.exe}"
                  }; then
                    mv -f -- "$_tmp" "$_file"
                  else
                    rm -f -- "$_tmp"
                    _stamp_write=0
                  fi
                fi
              elif (( _jq_rc != 4 )); then
                printf 'jsonPatch-%s: jq failed (%d) on %s\n' ${lib.escapeShellArg name} "$_jq_rc" "$_file" >&2
                _stamp_write=0
                exit "$_jq_rc"
              fi
            fi
          '';
        });
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.jsonPatches = lib.mkOption {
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

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {
        inherit withStamp;

        # --- [PACKAGE_SELECTION]

        pkgFor =
          name:
          if
            (pkgs.local or { }) ? ${name} && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name}
          then
            pkgs.local.${name}
          else
            pkgs.${name};

        # --- [APP_JSON]

        # Retained through Wave A until Wave B migrates catalog.nix onto local.jsonPatches
        mergeAppJson =
          {
            file,
            exe,
            patch,
            path ? [ ],
            indent ? "--indent 2",
          }:
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            (
              file=${lib.escapeShellArg file}
              [[ -f $file && -s $file && -w $file && ! -L $file ]] || exit 0
              /usr/bin/pgrep -qx ${lib.escapeShellArg exe} && exit 0
              current=$(<"$file")
              merged=$(${lib.getExe pkgs.jq} ${indent} -es \
                --argjson path ${lib.escapeShellArg (builtins.toJSON path)} \
                --argjson patch ${lib.escapeShellArg (builtins.toJSON patch)} '
                  select(length == 1) | .[0] | select(type == "object" and (getpath($path) | type == "object"))
                  | getpath($path) as $old | select($old + $patch != $old) | setpath($path; $old + $patch)
                ' <<<"$current") || exit 0
              if [[ -v DRY_RUN ]]; then
                echo "update $file"
                exit 0
              fi
              tmp=$(mktemp "$file.XXXXXX")
              trap 'rm -f "$tmp"' EXIT
              cp -p "$file" "$tmp"
              printf '%s\n' "$merged" >"$tmp"
              if [[ $(<"$file") == "$current" ]] && ! /usr/bin/pgrep -qx ${lib.escapeShellArg exe}; then
                mv -f "$tmp" "$file"
              fi
            )
          '';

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

      config.home.activation = lib.mapAttrs' (
        name: cfg: lib.nameValuePair "jsonPatch-${name}" (mkJsonPatch name cfg)
      ) config.local.jsonPatches;

      # --- [HOME_MANAGER] ---------------------------------------------------------------

      config.manual.manpages.enable = false;
      config.news.display = "silent";
    };
}
