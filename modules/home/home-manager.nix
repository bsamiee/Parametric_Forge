{ config, ... }:
let
  inherit (config.local) network;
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
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      # Every agent, Home Manager's own included, runs through a launcher named for it under the fleet's
      # label prefix, so Login Items lists each by name in place of sh
      options.launchd.agents = lib.mkOption {
        type = lib.types.attrsOf (
          lib.types.submodule (
            { name, ... }:
            {
              config = {
                waitForNixStore = lib.mkDefault false;
                config.Label = lib.mkOverride 900 "${network.reverseDns}.${name}";
              };
            }
          )
        );
      };

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      config._module.args = {

        # --- [PACKAGE_SELECTION]

        pkgFor =
          name:
          if pkgs.local ? ${name} && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name} then
            pkgs.local.${name}
          else
            pkgs.${name};

        # --- [WRAPPERS]

        wrapPackage =
          {
            package,
            bin ? package.meta.mainProgram,
            args,
          }:
          pkgs.symlinkJoin {
            inherit (package) pname version;
            paths = [ package ];
            meta.mainProgram = bin;
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            postBuild = ''wrapProgram "$out/bin/${bin}" ${lib.escapeShellArgs args}'';
          };

        # --- [STAMP_GATE]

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

        # --- [APP_JSON]

        # Apps holding their JSON settings in memory rewrite the file whole, so the patch merges at path while exe is closed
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

      # --- [HOME_MANAGER] ---------------------------------------------------------------

      config.manual.manpages.enable = false;
      config.news.display = "silent";
    };
}
