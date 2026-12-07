{
  flake.modules.homeManager.darwin =
    {
      chords,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # --- [CONFIG_JSON] ----------------------------------------------------------------
      karabinerJson = (pkgs.formats.json { }).generate "karabiner.json" {
        global = {
          check_for_updates = false;
          show_in_menu_bar = false;
          accessibility_monitoring = {
            focused_ui_element = false;
            focused_window = false;
          };
        };
        profiles = [
          {
            name = "Default profile";
            selected = true;
            complex_modifications.rules = chords.karabiner.rules ++ [
              {
                description = "Chrome: Cmd+T opens the Raycast Chrome new-tab command";
                manipulators = [
                  {
                    type = "basic";
                    from = {
                      key_code = "t";
                      modifiers.mandatory = [ "command" ];
                    };
                    to = [
                      { shell_command = "/usr/bin/open 'raycast://extensions/Codely/google-chrome/new-tab'"; }
                    ];
                    conditions = [
                      {
                        type = "frontmost_application_if";
                        bundle_identifiers = [ "^${lib.escapeRegex config.local.applications.chrome.id}$" ];
                      }
                    ];
                  }
                ];
              }
            ];
            virtual_hid_keyboard.keyboard_type_v2 = "ansi";
          }
        ];
      };

      # --- [STAGING] --------------------------------------------------------------------
      stage = pkgs.writeShellApplication {
        name = "stage-karabiner-config";
        text = ''
          target=${lib.escapeShellArg "${config.xdg.configHome}/karabiner/karabiner.json"}
          mkdir -p "''${target%/*}"
          tmp=''${ mktemp "$target.XXXXXX"; }
          trap 'rm -f "$tmp"' EXIT
          jq --slurpfile live "$target" ${lib.escapeShellArg ''
            $live[0] as $l
            | (.profiles | map(.name)) as $names
            | $l * .
            | .profiles = (.profiles | map(
                . as $p
                | (first($l.profiles[]? | select(.name == $p.name)) // {}) as $m
                | $m * $p
                | (if $m | has("selected") then .selected = $m.selected else . end)
              ))
              + [$l.profiles[]? | select(.name as $n | $names | index($n) | not)]
          ''} ${karabinerJson} >"$tmp" 2>/dev/null || cp ${karabinerJson} "$tmp"
          cmp -s "$tmp" "$target" || mv "$tmp" "$target"
          chmod 600 "$target"
        '';
      };
    in
    {
      # --- [ACTIVATION] -----------------------------------------------------------------
      home.activation.ensureKarabinerConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe stage}
      '';
    };
}
