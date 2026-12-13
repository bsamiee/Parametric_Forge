{
  flake.modules.homeManager.darwin =
    {
      chords,
      config,
      pkgs,
      ...
    }:
    let
      directory = ".config/karabiner";
      target = "${config.home.homeDirectory}/${directory}/karabiner.json";

      # --- [KARABINER_JSON] -------------------------------------------------------------

      inherit (pkgs.formats.json { }) generate;
      rules = chords.karabiner.rules;
      initialConfig = generate "karabiner.json" {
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
            complex_modifications = { inherit rules; };
            virtual_hid_keyboard.keyboard_type_v2 = "ansi";
          }
        ];
      };
    in
    {

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file."${directory}/assets/complex_modifications/chords.json".source =
        generate "karabiner-chords.json"
          {
            title = "Workstation Key Chords";
            inherit rules;
          };

      local.initialFiles.karabiner = {
        inherit target;
        source = initialConfig;
      };

      # Chord rules stay Forge-owned in every profile while devices, other rules and profiles stay editable
      local.jsonPatches.karabiner = {
        file = target;
        patch = rules;
        expr = ".profiles |= map(.complex_modifications.rules = $patch + ((.complex_modifications.rules // []) | map(select(.description | IN($patch[].description) | not))))";
      };
    };
}
