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

      # --- [KARABINER_JSON] -------------------------------------------------------------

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

      # --- [STAGE_KARABINER_CONFIG] -----------------------------------------------------

      savedMerge = ''
        $saved[0] as $saved
        | $saved * .
        | .profiles |= (
            map(.name) as $names
            | map(.name as $name | (first($saved.profiles[]? | select(.name == $name)) // {}) * del(.selected))
            + [$saved.profiles[]? | select(IN(.name; $names[]) | not)]
          )
      '';
      stage = pkgs.writeShellApplication {
        name = "stage-karabiner-config";
        runtimeInputs = [ pkgs.jq ];
        text = ''
          target=${lib.escapeShellArg "${config.xdg.configHome}/karabiner/karabiner.json"}
          mkdir -p "''${target%/*}"
          tmp=''${ mktemp "$target.XXXXXX"; }
          trap 'rm -f "$tmp"' EXIT
          jq --slurpfile saved "$target" ${lib.escapeShellArg savedMerge} ${karabinerJson} >"$tmp" 2>/dev/null || cp ${karabinerJson} "$tmp"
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
