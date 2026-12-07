{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      withStamp,
      ...
    }:
    let
      inherit (config.local) host applications;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      home = config.home.homeDirectory;
      jq = lib.getExe pkgs.jq;

      # --- [SERVER_CONFIG] --------------------------------------------------------------
      parallelsConfig = {
        vmHome = "${home}/Parallels";
        verboseLog = "on";
        cep = "off";
      };
      parallelsHash = parallelsConfig |> builtins.toJSON |> builtins.hashString "sha256";
    in
    lib.mkIf (host.hasGui && isDarwin) {
      # --- [SERVER] ---------------------------------------------------------------------
      home.activation.setParallelsServer = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        (
          prlsrvctl=${lib.escapeShellArg "${applications.parallels.path}/Contents/MacOS/prlsrvctl"}
          if [[ -x $prlsrvctl ]] && /usr/bin/pgrep -qx prl_disp_service; then
            parallels_sig() {
              local cfgs=() f s
              for f in /Library/Preferences/Parallels/{dispatcher,vmdirectorylist}.desktop.xml; do
                [[ ! -f $f ]] || cfgs+=("$f")
              done
              printf '%s' ${lib.escapeShellArg parallelsHash}
              if (( ''${#cfgs[@]} )); then
                s=''${ /usr/bin/stat -f '%m:%i' "''${cfgs[@]}"; }
                printf ':%s' "''${s//$'\n'/:}"
              fi
            }
            ${withStamp {
              name = "parallels-server";
              sig = "parallels_sig";
              body = ''
                if server=''${ "$prlsrvctl" info --json 2>/dev/null; } && user=''${ "$prlsrvctl" user list --json 2>/dev/null; }; then
                  vmHome=${lib.escapeShellArg parallelsConfig.vmHome}
                  cur_raw=''${ ${jq} -rn --argjson u "$user" --argjson s "$server" '$u[0].DEF_VM_HOME // "", $s["Verbose log"] // "", $s["CEP mechanism"] // ""'; }
                  mapfile -t cur <<<"$cur_raw"
                  [[ ''${cur[0]:-} == "$vmHome" ]] || run "$prlsrvctl" user set --def-vm-home "$vmHome"
                  [[ ''${cur[1]:-} == ${lib.escapeShellArg parallelsConfig.verboseLog} ]] || run "$prlsrvctl" set --verbose-log ${lib.escapeShellArg parallelsConfig.verboseLog}
                  [[ ''${cur[2]:-} == ${lib.escapeShellArg parallelsConfig.cep} ]] || run "$prlsrvctl" set --cep ${lib.escapeShellArg parallelsConfig.cep}
                else
                  _stamp_write=0
                fi
              '';
            }}
          fi
        )
      '';
    };
}
