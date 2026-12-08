{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {

      # --- [PREFERENCES] ----------------------------------------------------------------

      home.activation.setOrcaSlicerDeveloperMode =
        let
          exe = lib.escapeShellArg (baseNameOf config.local.applications.orcaSlicer.bins.orca-slicer);
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          (
            conf=${lib.escapeShellArg "${config.home.homeDirectory}/Library/Application Support/OrcaSlicer/OrcaSlicer.conf"}
            [[ -f $conf && -s $conf && -w $conf && ! -L $conf ]] || exit 0
            /usr/bin/pgrep -qx ${exe} && exit 0
            current=$(<"$conf")
            if ! merged=$(${lib.getExe pkgs.jq} --tab -es '
              select(length == 1) | .[0]
              | select(type == "object" and (.app | type == "object"))
              | select(.app.developer_mode != true or .app.show_unsupported_presets != true)
              | .app += {developer_mode: true, show_unsupported_presets: true}
            ' <<<"$current"); then
              exit 0
            fi
            if [[ -v DRY_RUN ]]; then
              echo "update $conf"
              exit 0
            fi
            tmp=$(mktemp "$conf.XXXXXX")
            trap 'rm -f "$tmp"' EXIT
            cp -p "$conf" "$tmp"
            printf '%s\n' "$merged" >"$tmp"
            if [[ -f $conf && ! -L $conf && $(<"$conf") == "$current" ]] && ! /usr/bin/pgrep -qx ${exe}; then
              mv -f "$tmp" "$conf"
            fi
          )
        '';
    };
}
