{chords, ...}: let
  bar = location: {
    pane = {
      _props = {
        size = 1;
        borderless = true;
      };
      plugin._props = {inherit location;};
    };
  };
in {
  programs.zellij.layouts.default.layout._children = [
    {
      default_tab_template._children = [
        (bar chords.zellij.aliases.top)
        {children = {};}
        (bar chords.zellij.aliases.bottom)
      ];
    }
  ];
}
