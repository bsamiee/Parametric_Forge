{
  flake.modules.homeManager.base =
    {
      chords,
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.theme) roles;
      inherit (config.local.zellij) modes tone;
      inherit (chords) layers;
      inherit (chords.zellij)
        hints
        next
        ribbon
        sheetKey
        ;

      # --- [STATUSBAR_SETTINGS] ---------------------------------------------------------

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
      hex = color: lib.fromHexString (lib.removePrefix "#" color.hex);
      layer = name: color: {
        inherit name;
        mark = layers.${name}.chip;
        color = hex color;
      };
      hyper = layer "hyper" roles.accent.secondary;
      super = layer "super" roles.accent.structural;
      group = owner: joined: entries: {
        layer = owner;
        inherit joined;
        hints = map (h: {
          key = h.k;
          word = h.l;
          keep = h.k == sheetKey;
        }) entries;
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
          |> lib.mapAttrs (_: hex);
        legend = [
          hyper
          super
        ];
        next = {
          inherit (next) key pipe chord;
          modes = ribbonModes |> lib.attrNames |> lib.remove "locked";
          layer = hyper;
        };
        ribbons = lib.mapAttrs (
          name: m:
          let
            fill = roles.mode.${name};
          in
          {
            inherit (m) chip;
            fill = hex fill;
            label = hex (if fill == roles.surface.selected then roles.text.primary else roles.text.inverse);
            note = m.note or null;
            groups = fixedGroups.${name} or [ (group null false (hints m.rows)) ];
            done = m.done or true;
          }
        ) ribbonModes;
        inherit asks permissions;
      };
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.zellij = {
        inherit asks;
        statusbar = {
          source = "${
            pkgs.local.zellij-statusbar.override {
              settings = pkgs.writeText "statusbar.json" (builtins.toJSON settings);
            }
          }/bin/statusbar.wasm";
          inherit permissions;
        };
      };
    };
}
