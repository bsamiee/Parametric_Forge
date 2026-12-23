{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.sccache (
  finalAttrs: old: {
    version = "0.22.0-unstable-2026-12-22";
    src = fetchFromGitHub {
      owner = "mozilla";
      repo = "sccache";
      rev = "fc358bfb5ead3d6677c672f6dd9e316bbc3c85fd";
      hash = "sha256-YCzyKtw549rCjJCV5nh3sPEUlgIVGRIdafeDxsc0bcE=";
    };
    cargoHash = "sha256-xKxV4SQc1R8v221EF6aoVT+Wnj4gRPLThIyzhca82RM=";
    patches = [ ];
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
