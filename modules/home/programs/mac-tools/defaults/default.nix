{
  config,
  lib,
  ...
}: let
  readers = {
    "com.apple.dock" = "/usr/bin/killall Dock";
    "com.apple.finder" = "/usr/bin/killall Finder";
    "com.apple.controlcenter" = "/usr/bin/killall ControlCenter";
    pbs = "/System/Library/CoreServices/pbs -update";
  };
  managed = rows: lib.attrNames (lib.filterAttrs (_: v: v != null) rows);
  values = domain:
    lib.concatMapStrings (key: "/usr/bin/defaults read ${domain} ${lib.escapeShellArg key} 2>/dev/null || echo absent\n") (managed (config.targets.darwin.defaults.${domain} or {}))
    + lib.concatMapStrings (key: "/usr/bin/defaults -currentHost read ${domain} ${lib.escapeShellArg key} 2>/dev/null || echo absent\n") (managed (config.targets.darwin.currentHostDefaults.${domain} or {}));
in {
  imports = [
    ./input.nix
    ./interface.nix
    ./system.nix
  ];

  config = {
    home.activation = {
      readDefaults = lib.hm.dag.entryBefore ["setDarwinDefaults"] (''
          defaultsRead=$(mktemp -d)
        ''
        + lib.concatStrings (lib.mapAttrsToList (domain: _: ''
            { ${values domain}true; } >"$defaultsRead/${domain}"
          '')
          readers));
      rereadDefaults = lib.hm.dag.entryAfter ["setDarwinDefaults"] (lib.concatStrings (lib.mapAttrsToList (domain: command: ''
            if ! { ${values domain}true; } | cmp -s "$defaultsRead/${domain}" -; then
              run ${command}
            fi
          '')
          readers)
        + ''
          rm -rf "$defaultsRead"
        '');

      # --- [SCREEN_CAPTURE_HINTS]
      screenCaptureHints = lib.hm.dag.entryAfter ["writeBoundary"] ''
        approvals="$HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
        if [ -f "$approvals" ]; then
          changed=0
          while IFS= read -r client; do
            for key in kScreenCapturePrivacyHintDate kScreenCaptureApprovalLastAlerted; do
              keypath="$(printf '%s' "$client" | /usr/bin/sed 's/\./\\./g').$key"
              if [ "$(/usr/bin/plutil -extract "$keypath" raw -o - "$approvals" 2>/dev/null)" != 4000-01-01T00:00:00Z ]; then
                run /usr/bin/plutil -replace "$keypath" -date 4000-01-01T00:00:00Z "$approvals"
                changed=1
              fi
            done
          done < <(/usr/bin/plutil -convert xml1 -o - "$approvals" | /usr/bin/xmllint --xpath '/plist/dict/key/text()' -)
          if [ "$changed" = 1 ] && /usr/bin/pgrep -qx replayd; then
            run /usr/bin/killall -9 replayd
          fi
        fi
      '';
    };
  };
}
