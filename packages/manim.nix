{
  fetchFromGitHub,
  ffmpeg-full,
  mkPackageOverride,
  pkgs,
  python3Packages,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.manim.override {
    python3Packages = python3Packages.overrideScope (
      _final: prev: {
        pyglet = prev.pyglet.override { inherit ffmpeg-full; };
      }
    );
  })
  (
    finalAttrs: _old: {
      version = "0.30.0a1";
      src = fetchFromGitHub {
        owner = "ManimCommunity";
        repo = "manim";
        tag = "v${finalAttrs.version}";
        hash = "sha256-88Ep52k4qL2QoJaMVZyA+76LLcuw3HoFD9KIOmd/gP8=";
      };
      passthru.nixUpdate = [ "--version=unstable" ];
    }
  )
