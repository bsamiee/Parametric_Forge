{ toolset, ... }:
let
  inherit (toolset.tools.whisper-cli) flags models;
in
{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.whisper-cpp =
    {
      lib,
      manifest,
      pkgs,
      ...
    }:
    let
      assets = lib.mapAttrs (_: name: pkgs.fetchurl { inherit (manifest.pins.${name}) url hash; }) models;
    in
    {
      package = lib.mkDefault pkgs.whisper-cpp;
      flags = assets // flags;
      passthru.models = assets;
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    { lib, pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.whisper-cpp ];

      # --- [CONFIG_FILES]

      xdg.dataFile = lib.concatMapAttrs (_: model: {
        "whisper/${model.name}".source = model;
      }) pkgs.wrapped.whisper-cpp.models;
    };
}
