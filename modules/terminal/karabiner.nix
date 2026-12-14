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
      directory = ".config/karabiner";
      karabinerJson = "${config.home.homeDirectory}/${directory}/karabiner.json";

      # --- [KARABINER_JSON] -------------------------------------------------------------

      inherit (pkgs.formats.json { }) generate;
      inherit (chords.karabiner) rules;
    in
    {

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file."${directory}/assets/complex_modifications/chords.json".source =
        generate "karabiner-chords.json"
          {
            title = "Workstation Key Chords";
            inherit rules;
          };

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Chord rules stay declared in every profile while devices, other rules and profiles stay editable
      local.activationStamps.karabiner = {
        key = builtins.toJSON rules;
        existPaths = [ karabinerJson ];
      };
      home.activation.karabiner = lib.hm.dag.entryAfter [ "linkGeneration" ] (
        lib.hm.generators.mkImpureConfigMerger {
          inherit pkgs;
          format = "json";
          path = karabinerJson;
          empty = builtins.toJSON {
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
                virtual_hid_keyboard.keyboard_type_v2 = "ansi";
              }
            ];
          };
          staticSettings = generate "karabiner-rules.json" rules;
          # jaq has no IN builtin, so rule descriptions compare through all
          jqOperation = "$dynamic | .profiles[].complex_modifications |= (. // {} | .rules = $static + ((.rules // []) | map(select(.description as $d | all($static[]; .description != $d)))))";
        }
      );
    };
}
