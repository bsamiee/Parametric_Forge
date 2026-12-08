{
  fetchFromGitHub,
  fetchpatch2,
  lib,
  mkPackageOverride,
  pkgs,
  stdenv,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.zellij-unwrapped.override {
    withTerminal = false;
  })
  (
    finalAttrs: old:
    {
      version = "0.46.1";
      src = fetchFromGitHub {
        owner = "zellij-org";
        repo = "zellij";
        tag = "v${finalAttrs.version}";
        hash = "sha256-sLH3ox4DY6JkrQAaI8IxnA7or1458gF4nEKBuPuQPI8=";
      };
      cargoHash = "sha256-qkXg4Vt+x3r1zka5htPtlO28B6bh+oiKGsinCdBASFA=";
      buildInputs = old.buildInputs ++ [ pkgs.aws-lc ];
      patches =
        map
          (
            patch:
            fetchpatch2 {
              url = "https://github.com/zellij-org/zellij/commit/${patch.rev}.patch";
              excludes = [ "CHANGELOG.md" ];
              inherit (patch) hash;
            }
          )
          [
            {
              rev = "2d26ee5c630eec3f958493da466c2122d8f75584";
              hash = "sha256-J+etRhM2DCAc9vbaH/WjIDLi70Ubs40Yw1/nv4f4B0E=";
            }
            {
              rev = "c340372545d0533fee95b49e181ba75cec086565";
              hash = "sha256-UL6qm7CO/N5wqE9feK24tr8LVsp4nzdNwp+fAQGemZY=";
            }
            {
              rev = "bc4a09876518590663317c0d76bf0eb92440bd9a";
              hash = "sha256-PEi77YB3w3Ij/CRAtemliGCQSBf4V79m792vyfzk4QU=";
            }
            {
              rev = "b161064bb7f824c31ce5c6480b297b8b800c326c";
              hash = "sha256-JoeQvHNncGNJlL0AAC4gavakpQ2xB7lagg2JvwA1yPc=";
            }
            {
              rev = "2b5d697e8bd6976711b2e79767b8fcc99c70f89d";
              hash = "sha256-iB3g2wmindz9pbfoOyhiziABLe6WLLqq63n/GozfhR0=";
            }
            {
              rev = "fd815c493dfb8bc480aa49fddbca99618bfe9d54";
              hash = "sha256-WdqpEtSQwPe54Q+GKWkWbkSBCAhaqWb4IUlkK4EGAyQ=";
            }
          ]
        ++ [
          ./synchronized-update-idle-cap.patch
          ./cli-config-on-demand.patch
          ./layout-metadata-contents-on-disk.patch
          ./conditional-resurrect-clear.patch
        ];
      passthru.ciWeight = 21;
    }
    // lib.optionalAttrs stdenv.hostPlatform.isDarwin {
      # libz-sys's bundled zlib fails against the SDK's stdio.h, so -lz links a static zlib in place of curl's propagated dylib
      buildInputs = lib.remove pkgs.curl old.buildInputs ++ [
        pkgs.aws-lc
        (pkgs.zlib.override { shared = false; })
      ];
      dontCargoUseSystemLibs = true;
      cargoBuildFeatures = old.cargoBuildFeatures ++ [ "isahc/static-curl" ];
      env = old.env // {
        AWS_LC_SYS_USE_SYSTEM = 1;
        NIX_LDFLAGS = "-dead_strip_dylibs";
      };
    }
  )
