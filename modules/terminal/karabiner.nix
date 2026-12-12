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
      target = "${config.xdg.configHome}/karabiner/karabiner.json";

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
            complex_modifications.rules = chords.karabiner.rules;
            virtual_hid_keyboard.keyboard_type_v2 = "ansi";
          }
        ];
      };

      # --- [STAGE_KARABINER_CONFIG] -----------------------------------------------------

      savedMerge = ''
        (($saved | select(length == 1)[0] | objects) // error("expected one Karabiner configuration object")) as $saved
        | $saved * .
        | .profiles |= (
            map(.name) as $names
            | map(.name as $name | (first($saved.profiles[]? | select(.name == $name)) // {}) * del(.selected))
            + [$saved.profiles[]? | select(IN(.name; $names[]) | not)]
          )
        | (select(any(.profiles[]; .selected == true) | not) | .profiles[0].selected) = true
      '';
      stage = pkgs.writeShellApplication {
        name = "stage-karabiner-config";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.diffutils
          pkgs.jq
        ];
        text = ''
          enable -f mktemp mktemp 2>/dev/null || :
          enable -f rm rm 2>/dev/null || :
          enable -f chmod chmod 2>/dev/null || :
          target=${lib.escapeShellArg target}
          [[ -d ''${target%/*} ]] || mkdir -p "''${target%/*}"
          tmp=''${ mktemp "$target.XXXXXX"; }
          trap 'rm -f -- "$tmp"' EXIT
          if [[ ! -e "$target" && ! -L "$target" ]] || [[ -f "$target" && -r "$target" && ! -s "$target" ]]; then
            cp ${karabinerJson} "$tmp"
          elif [[ ! -f "$target" || ! -r "$target" ]] || ! jq -e --slurpfile saved "$target" ${lib.escapeShellArg savedMerge} ${karabinerJson} >"$tmp"; then
            printf 'warning: could not merge %s; keeping the saved configuration unchanged\n' "$target" >&2
            exit 0
          fi
          # A symlink is replaced even when equal, since chmod would follow it into the read-only store
          if [[ -L $target ]] || ! cmp -s "$tmp" "$target"; then
            mv -f -- "$tmp" "$target"
          fi
          chmod -- 600 "$target"
        '';
      };
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.activationStamps.ensureKarabinerConfig.paths = [
        (lib.escapeShellArg target)
      ];

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.ensureKarabinerConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe stage}
      '';
    };
}
