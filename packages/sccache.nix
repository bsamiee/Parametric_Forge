{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sccache (
  finalAttrs: old: {
    version = "0.23.0-unstable-2026-12-23";
    src = fetchFromGitHub {
      owner = "mozilla";
      repo = "sccache";
      rev = "d574a6d7df2c4a7949cb55b9ea401a195e89725b";
      hash = "sha256-T70qktUXoame/FWE8VpchY/+rOK6OrfbPZq0BSoh54o=";
    };
    cargoHash = "sha256-a8+9zqhgpiszwXqTUI0/I3DlxL6IN/ZhPuFPWWVM5lg=";
    patches = [ ../modules/packages/patches/sccache-lint-drivers.patch ];
    postPatch = old.postPatch or "" + ''
      substituteInPlace src/server.rs --replace-fail \
        'self.cache_misses += rhs.cache_misses;' \
        'self.cache_misses += rhs.cache_misses;
        self.direct_cache_hits += rhs.direct_cache_hits;
        self.direct_cache_misses += rhs.direct_cache_misses;'
      substituteInPlace src/compiler/rust.rs --replace-fail \
        'if var == "CARGO_MAKEFLAGS"' \
        'if !["BIN_", "CRATE_NAME", "MANIFEST_", "PKG_", "PRIMARY_PACKAGE", "RUSTC_CURRENT_DIR", "TARGET_TMPDIR"]
                .iter()
                .any(|name| var.starts_with(&format!("CARGO_{name}")))'
      substituteInPlace src/compiler/c.rs --replace-fail \
        '&& !too_hard_for_preprocessor_cache_mode;' \
        '&& !too_hard_for_preprocessor_cache_mode
                && (env_vars.iter().all(|(name, _)| name != "OUT_DIR")
                    || compile_basedirs(&env_vars, storage.basedirs())
                        .iter()
                        .any(|dir| absolute_input_path.as_os_str().as_encoded_bytes().starts_with(dir)));'
    '';
    passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
    meta = old.meta // {
      changelog = "https://github.com/mozilla/sccache/commits/${finalAttrs.src.rev}";
    };
  }
)
