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
      pH = chords.zellij.prefix.hyper;
      inherit (chords) modes layers;
      inherit (chords.zellij) next;
      modeTable = config.local.zellij.modes;
      statusbarPermissions = [
        "ReadApplicationState"
        "ChangeApplicationState"
        "RunActionsAsUser"
        "ReadPaneContents"
        "Reconfigure"
      ];

      # --- [STATUSBAR_DATA] -------------------------------------------------------------
      hex = color: color.hex |> lib.removePrefix "#" |> lib.fromHexString;
      barLayer = n: color: {
        mark = layers.${n}.chip;
        color = hex color;
        name = lib.toLower layers.${n}.name;
      };
      hyper = barLayer "hyper" roles.accent.secondary;
      super = barLayer "super" roles.accent.structural;
      hint = h: {
        key = h.k;
        word = h.l;
        keep = h.k == chords.zellij.sheetKey;
      };
      group = layer: joined: hints: {
        inherit layer joined;
        hints = map hint hints;
      };
      specialGroups = {
        normal = [
          (group hyper false chords.zellij.ribbon.hyperGroup)
          (group super false chords.zellij.ribbon.superGroup)
        ];
        locked = [
          (group hyper true [
            {
              k = modes.locked.exitKey;
              l = "unlock";
            }
          ])
        ];
      };
      groupsOf =
        name: m:
        specialGroups.${name} or [
          (
            m.rows or [ ]
            |> lib.filter (x: x ? hint)
            |> lib.sort (a: b: a.hint.rank < b.hint.rank)
            |> map (x: {
              k = x.hint.k or (builtins.head x.keys);
              inherit (x.hint) l;
            })
            |> group null false
          )
        ];
      ribbon =
        name: m:
        let
          fill = roles.mode.${name};
        in
        {
          inherit (m) chip;
          fill = hex fill;
          label = hex (
            if fill.hex == roles.surface.selected.hex then roles.text.primary else roles.text.inverse
          );
          note = m.note or null;
          groups = groupsOf name m;
          done = m.done or true;
        };
      ribbonModes = modeTable // {
        normal = {
          chip = "NORMAL";
          done = false;
        };
      };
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
      statusbarData = builtins.toJSON {
        palette = lib.mapAttrs (_: hex) {
          surface = roles.surface.surface;
          fg = roles.text.primary;
          muted = roles.text.muted;
          subtle = roles.text.subtle;
          selected = roles.surface.selected;
          inverse = roles.text.inverse;
          focus = roles.accent.primary;
          session = roles.accent.secondary;
          run = roles.inbox.working;
          idle = roles.state.info;
          need = roles.inbox.needs_you;
          fail = roles.inbox.failed;
        };
        legend = [
          hyper
          super
        ];
        next = {
          inherit (next) key pipe;
          chord = "${pH} ${next.key}";
          modes = ribbonModes |> lib.attrNames |> lib.remove "locked";
          layer = hyper;
        };
        ribbons = lib.mapAttrs ribbon ribbonModes;
        inherit asks;
        permissions = statusbarPermissions;
      };

      # --- [PLUGIN] ---------------------------------------------------------------------
      statusbar = pkgs.local.zellij-statusbar.override {
        data = pkgs.writeText "statusbar.json" statusbarData;
      };
    in
    {
      # --- [EXPORTS] --------------------------------------------------------------------
      options.local.zellij = lib.mkOption {
        type = lib.types.submodule {
          options = {
            asks = lib.mkOption {
              readOnly = true;
              type = lib.types.attrsOf lib.types.anything;
              default = asks;
            };
            statusbar = lib.mkOption {
              readOnly = true;
              type = lib.types.attrsOf lib.types.anything;
              default = {
                source = "${statusbar}/bin/statusbar.wasm";
                permissions = statusbarPermissions;
              };
            };
          };
        };
      };
    };
}
