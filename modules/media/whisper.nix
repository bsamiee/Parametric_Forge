{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.whisper-cpp =
    {
      lib,
      manifest,
      pkgFor,
      pkgs,
      ...
    }:
    let
      models = lib.mapAttrs (_: name: pkgs.fetchurl { inherit (manifest.pins.${name}) url hash; }) {
        "-m" = "whisper-large-v3-turbo";
        "-vm" = "whisper-vad";
      };
    in
    {
      package = lib.mkDefault (pkgFor "whisper-cpp");
      flags = models // {
        "--language" = "auto";
        "--vad" = true;
      };
      passthru.models = models;
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.media =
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
