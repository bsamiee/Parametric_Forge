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
      inherit (config.local) applications;
      cfgDir = "${config.xdg.configHome}/karabiner";
      jsonFormat = pkgs.formats.json { };

      # --- [RULES] ----------------------------------------------------------------------
      chordRules = chords.karabiner.rules ++ [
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
                  bundle_identifiers = [ "^${lib.escapeRegex applications.chrome.id}$" ];
                }
              ];
            }
          ];
        }
      ];

      # --- [CONFIG_JSON] ----------------------------------------------------------------
      karabinerJson = jsonFormat.generate "karabiner.json" {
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
            complex_modifications.rules = chordRules;
            virtual_hid_keyboard.keyboard_type_v2 = "ansi";
          }
        ];
      };

      # --- [MERGE_PROGRAM] --------------------------------------------------------------
      mergeProgram = ''
        ($live[0] | if type == "object" and ((.profiles // []) | type == "array") and all(.profiles[]?; type == "object") then . else null end) as $l
        | if $l == null then . else
          (.profiles | map(.name)) as $names
          | $l * .
          | .profiles = (.profiles | map(
              . as $p
              | (first($l.profiles[]? | select(.name == $p.name)) // {}) as $m
              | $m * $p
              | (if $m | has("selected") then .selected = $m.selected else . end)
            ))
            + [$l.profiles[]? | select(.name as $n | $names | index($n) | not)]
          end
      '';

      # --- [STAGING] --------------------------------------------------------------------
      target = "${cfgDir}/karabiner.json";
      stamp = "${config.xdg.stateHome}/karabiner-config.stamp";

      stageConfig = pkgs.writeShellApplication {
        name = "stage-karabiner-config";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.jq
        ];
        text = ''
          src=${karabinerJson}
          target=${lib.escapeShellArg target}
          stamp=${lib.escapeShellArg stamp}
          meta=""
          [[ -f $target ]] && meta=''${ stat -c '%Y:%s:%a' "$target"; }
          [[ -n $meta && -r $stamp ]] && IFS= read -r prev <"$stamp" && [[ $prev == "$src:$meta" ]] && exit 0
          mkdir -p ${lib.escapeShellArg cfgDir} ${lib.escapeShellArg config.xdg.stateHome}
          tmp=''${ mktemp; }
          staged=""
          trap 'rm -f "$tmp" ''${staged:+"$staged"}' EXIT
          { [[ -f $target ]] && jq --slurpfile live "$target" ${lib.escapeShellArg mergeProgram} "$src" >"$tmp" 2>/dev/null; } || cp "$src" "$tmp"
          if ! cmp -s "$tmp" "$target" 2>/dev/null; then
            staged=''${ mktemp "$target.XXXXXX"; }
            install -m 600 "$tmp" "$staged"
            mv "$staged" "$target"
            staged=""
          elif [[ ''${meta##*:} != 600 ]]; then
            chmod 600 "$target"
          fi
          printf '%s:%s\n' "$src" "''${ stat -c '%Y:%s:%a' "$target"; }" >"$stamp"
        '';
      };
    in
    {
      # --- [KARABINER_CONFIG] -----------------------------------------------------------
      home.activation.ensureKarabinerConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe stageConfig}
      '';
    };
}
