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

      home.activation.setBambuStudioDeveloperMode =
        let
          exe = lib.escapeShellArg (baseNameOf config.local.applications.bambuStudio.bins.bambu-studio);
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          (
            conf=${lib.escapeShellArg "${config.home.homeDirectory}/Library/Application Support/BambuStudio/BambuStudio.conf"}
            [[ -f $conf && -s $conf && -w $conf && ! -L $conf ]] || exit 0
            /usr/bin/pgrep -qx ${exe} && exit 0
            current=$(<"$conf")
            # Bambu Studio stores the effective slicing mode separately from Developer Mode.
            if ! merged=$(${lib.getExe pkgs.jq} --tab -es '
              select(length == 1) | .[0]
              | select(type == "object" and (.app | type == "object"))
              | select(.app.developer_mode != true or .app.user_mode != "develop")
              | .app += {developer_mode: true, user_mode: "develop"}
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
