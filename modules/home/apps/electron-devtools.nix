{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      home = config.home.homeDirectory;
      support = if isDarwin then "${home}/Library/Application Support" else config.xdg.configHome;
      jq = lib.getExe pkgs.jq;

      # --- [JSON_MERGE] -----------------------------------------------------------------
      jsonKeyCheck =
        file: keys:
        let
          checks =
            keys
            |> lib.mapAttrsToList (
              k: v:
              let
                head = "[[:blank:]]*${lib.escapeRegex (builtins.toJSON k)}[[:blank:]]*:[[:blank:]]*${lib.escapeRegex (builtins.toJSON v)}([[:blank:]]*,)?[[:blank:]]*";
              in
              ''_pat="''${_nl}"${lib.escapeShellArg head}"(//[^''${_nl}]*)?''${_nl}" && [[ $_wrapped =~ $_pat ]]''
            )
            |> lib.concatStringsSep " && ";
        in
        ''[[ -s ${lib.escapeShellArg file} ]] && _wrapped="''${_nl}$(<${lib.escapeShellArg file})''${_nl}" && ${checks}'';
      jsonMerge = file: keys: ''
        if ! { ${jsonKeyCheck file keys}; }; then
          _f=${lib.escapeShellArg file}
          _in="{}"
          [[ ! -s $_f ]] || _in=$(<"$_f")
          _out=''${ ${jq} ${lib.escapeShellArg ". + ${builtins.toJSON keys}"} <<<"$_in"; }
          if [[ $_out != "$_in" ]]; then
            if [[ -v DRY_RUN ]]; then
              echo "update $_f"
            else
              mkdir -p "''${_f%/*}"
              printf '%s\n' "$_out" >"$_f.tmp" && mv -f "$_f.tmp" "$_f"
            fi
          fi
        fi
      '';
    in
    lib.mkIf host.hasGui {
      # --- [DEVTOOLS] -------------------------------------------------------------------
      home.activation.setElectronDevTools = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        (
          _nl=$'\n'
          ${jsonMerge "${support}/Claude/developer_settings.json" { allowDevTools = true; }}
          ${jsonMerge "${support}/discord/settings.json" {
            DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING = true;
          }}
        )
      '';
    };
}
