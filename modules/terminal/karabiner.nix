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

      # --- [SEED_KARABINER_CONFIG] ------------------------------------------------------

      seed = pkgs.writeShellApplication {
        name = "seed-karabiner-config";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          target=${lib.escapeShellArg target}
          [[ ! -e $target && ! -L $target ]] || exit 0
          mkdir -p -- "''${target%/*}"
          tmp=$(mktemp "$target.XXXXXX")
          trap 'rm -f -- "$tmp"' EXIT
          cat ${initialConfig} >"$tmp"
          ln -T -- "$tmp" "$target" || [[ -e $target || -L $target ]]
        '';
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

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.ensureKarabinerConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe seed}
      '';
    };
}
