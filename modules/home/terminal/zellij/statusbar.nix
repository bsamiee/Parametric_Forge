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
      inherit (chords.zellij) next ribbon sheetKey;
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

      # --- [STATUSBAR_DATA] -------------------------------------------------------------
      hex = color: lib.fromHexString (lib.removePrefix "#" color.hex);
      layer = name: color: {
        inherit name;
        mark = layers.${name}.chip;
        color = hex color;
      };
      hyper = layer "hyper" roles.accent.secondary;
      super = layer "super" roles.accent.structural;
      group = layer: joined: hints: {
        inherit layer joined;
        hints = map (h: {
          key = h.k;
          word = h.l;
          keep = h.k == sheetKey;
        }) hints;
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
      data = {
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
          inherit (next) key pipe;
          chord = "${layers.hyper.zellij} ${next.key}";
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
            groups =
              fixedGroups.${name} or [
                (
                  m.rows
                  |> lib.filter (r: r ? hint)
                  |> map (r: {
                    k = r.hint.k or (lib.head r.keys);
                    inherit (r.hint) l;
                  })
                  |> group null false
                )
              ];
            done = m.done or true;
          }
        ) ribbonModes;
        inherit asks permissions;
      };
    in
    {
      # --- [EXPORTS] --------------------------------------------------------------------
      local.zellij = {
        inherit asks;
        statusbar = {
          source = "${
            pkgs.local.zellij-statusbar.override {
              data = pkgs.writeText "statusbar.json" (builtins.toJSON data);
            }
          }/bin/statusbar.wasm";
          inherit permissions;
        };
      };
    };
}
