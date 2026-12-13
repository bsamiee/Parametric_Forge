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
      settings = {
        palette = theme.u32Of tone;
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
          modes = modes |> lib.attrNames |> lib.remove "locked";
          layer = hyper;
        };
        done = hintOf true done;
        ribbons = lib.mapAttrs (name: m: {
          inherit (m) chip;
          fill = m.fill.u32;
          label =
            ({ ${roles.surface.selected.hex} = roles.text.primary; }.${m.fill.hex} or roles.text.inverse).u32;
          note = m.note or null;
          groups = fixedGroups.${name} or [ (group null false (hints m.rows)) ];
          done = m.done or true;
        }) modes;
        inherit asks permissions;
      };
    in
    {
      source = "${pkgs.local.zellij-statusbar}/bin/statusbar.wasm";
      settingsJson = builtins.toJSON settings;
      inherit permissions;
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.zellij = {
    inherit asks mkStatusbar;
  };
}
