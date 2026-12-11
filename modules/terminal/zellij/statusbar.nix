{ config, lib, ... }:
let
  inherit (config.local) theme;
  inherit (theme) roles;
  inherit (config.local.zellij) done modes tone;

  # --- [STATUSBAR_SETTINGS] -------------------------------------------------------------

  permissions = [
    "ReadApplicationState"
    "ChangeApplicationState"
    "RunActionsAsUser"
    "ReadPaneContents"
    "Reconfigure"
  ];
  asks = {
    kinds = {
      Question = "question";
      Permission = "permission";
      Auth = "login";
    };
    sources = {
      Bell = "bell";
      Notification = "notice";
      Watch = "watch";
    };
    other = "input";
  };

  mkStatusbar =
    pkgs: chords:
    let
      inherit (chords) layers;
      inherit (chords.zellij)
        hints
        next
        ribbon
        sheetKey
        ;
      layer = name: color: {
        inherit name;
        mark = layers.${name}.chip;
        color = color.u32;
      };
      hyper = layer "hyper" roles.accent.secondary;
      super = layer "super" roles.accent.structural;
      hintOf = keep: h: {
        key = h.k;
        word = h.l;
        inherit keep;
      };
      group = owner: joined: entries: {
        layer = owner;
        inherit joined;
        hints = map (h: hintOf (h.k == sheetKey) h) entries;
      };
      fixedGroups = {
        normal = [
          (group hyper false ribbon.hyperGroup)
          (group super false ribbon.superGroup)
        ];
        locked = [
          (group hyper true [
            {
              k = chords.unlockKey;
              l = "unlock";
            }
          ])
        ];
      };
      ribbonModes = modes // {
        normal = {
          chip = "NORMAL";
          fill = roles.state.success;
          done = false;
        };
      };
      settings = {
        palette =
          tone
          |> lib.getAttrs [
            "surface"
            "fg"
            "muted"
            "subtle"
            "selected"
            "inverse"
            "focus"
            "session"
            "run"
            "idle"
            "need"
            "fail"
          ]
          |> theme.u32Of;
        legend = [
          hyper
          super
        ];
        next = {
          inherit (next)
            key
            word
            pipe
            chord
            ;
          modes = ribbonModes |> lib.attrNames |> lib.remove "locked";
          layer = hyper;
        };
        done = hintOf true done;
        ribbons = lib.mapAttrs (name: m: {
          inherit (m) chip;
          fill = m.fill.u32;
          label = (if m.fill == roles.surface.selected then roles.text.primary else roles.text.inverse).u32;
          note = m.note or null;
          groups = fixedGroups.${name} or [ (group null false (hints m.rows)) ];
          done = m.done or true;
        }) ribbonModes;
        inherit asks permissions;
      };
      settingsJson = builtins.toJSON settings;
      validated = pkgs.runCommand "zellij-statusbar-validated" { } ''
        ${lib.getExe pkgs.buildPackages.wasmtime} run -C cache=n \
          ${pkgs.local.zellij-statusbar.check}/bin/settings-check.wasm \
          < ${pkgs.writeText "statusbar-settings.json" settingsJson}
        ln -s ${pkgs.local.zellij-statusbar}/bin/statusbar.wasm "$out"
      '';
    in
    {
      source = validated;
      inherit permissions settingsJson;
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.zellij = {
    inherit asks mkStatusbar;
  };
}
