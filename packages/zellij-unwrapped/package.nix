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
      # Darwin libz-sys's bundled zlib fails against the SDK's stdio.h, so -lz links a static zlib in place of curl's propagated dylib
      buildInputs =
        lib.subtractLists (lib.optional stdenv.hostPlatform.isDarwin pkgs.curl) old.buildInputs
        ++ [ pkgs.aws-lc ]
        ++ lib.optional stdenv.hostPlatform.isDarwin (pkgs.zlib.override { shared = false; });
      patches =
        map
          (
            patch:
            fetchpatch2 {
              name = "${patch.name}.patch";
              url = "https://github.com/zellij-org/zellij/commit/${patch.rev}.patch?full_index=1";
              excludes = [ "CHANGELOG.md" ];
              inherit (patch) hash;
            }
          )
          [
            {
              name = "render-after-floating-pane-pin";
              rev = "2d26ee5c630eec3f958493da466c2122d8f75584";
              hash = "sha256-jI+z9TmMwZbPTbjkKFrUd+b1xjKkeiL1TKwh+OX7R/A=";
            }
            {
              name = "retry-render-on-stalled-synchronized-update";
              rev = "c340372545d0533fee95b49e181ba75cec086565";
              hash = "sha256-MwWQ4OypXlZGAynXXtj2VDKk2V3Y/TuWrPincFJWpl0=";
            }
            {
              name = "break-pane-at-requested-position";
              rev = "bc4a09876518590663317c0d76bf0eb92440bd9a";
              hash = "sha256-5jmuTpodDeTp51fOvsaSIlNT9GmGLUp0ymgp0CD6iWc=";
            }
            {
              name = "serialize-new-tab-cwd";
              rev = "b161064bb7f824c31ce5c6480b297b8b800c326c";
              hash = "sha256-cWX/fBlimfYs1HX0p17anRDTdewWlDyQIIiB09UYRPc=";
            }
            {
              name = "keep-stacked-bars-in-viewport";
              rev = "2b5d697e8bd6976711b2e79767b8fcc99c70f89d";
              hash = "sha256-pmus2tUSdlfDSUElmWleKvpRDu1Cw+Opss7h2JU7ijc=";
            }
            {
              name = "ignore-xtsave-xtrestore";
              rev = "fd815c493dfb8bc480aa49fddbca99618bfe9d54";
              hash = "sha256-qCi5dop3QgFCpYZdFkkPu5hCQmZ/3jeN3Gu+QgHccIo=";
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
      dontCargoUseSystemLibs = true;
      cargoBuildFeatures = old.cargoBuildFeatures ++ [ "isahc/static-curl" ];
      env = old.env // {
        AWS_LC_SYS_USE_SYSTEM = 1;
        NIX_LDFLAGS = "-dead_strip_dylibs";
      };
    }
  )
