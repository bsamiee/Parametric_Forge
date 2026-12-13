{
  fetchFromGitHub,
  ffmpeg-full,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  python3Packages,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.manim.override {
    # av keeps nixpkgs FFmpeg, since PyAV 19.0.1's CUDA stub lacks the CUarray types FFmpeg 9.1's hwcontext_cuda.h reads
    python3Packages = python3Packages.overrideScope (
      _final: prev: {
        manim = prev.manim.override { ffmpeg = ffmpeg-full; };
        pyglet = prev.pyglet.override { inherit ffmpeg-full; };
      }
    );
  })
  (
    finalAttrs: old: {
      version = "0.30.0a1";
      src = fetchFromGitHub {
        owner = "ManimCommunity";
        repo = "manim";
        tag = "v${finalAttrs.version}";
        hash = "sha256-88Ep52k4qL2QoJaMVZyA+76LLcuw3HoFD9KIOmd/gP8=";
      };
      passthru = {
        dependencies = old.passthru.dependencies ++ old.passthru.optional-dependencies.typst;
        updateScript = nix-update-script { extraArgs = [ "--version=unstable" ]; };
      };
    }
  )
