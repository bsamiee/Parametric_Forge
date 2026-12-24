{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config) xdg;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      configHome =
        if isDarwin then
          "${config.home.homeDirectory}/Library/Application Support/Mozilla.sccache"
        else
          "${xdg.configHome}/sccache";
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.local.sccache ];

      # --- [SCCACHE] --------------------------------------------------------------------

      home.sessionVariables =
        lib.genAttrs (
          [
            "RUSTC_WRAPPER"
            "CMAKE_C_COMPILER_LAUNCHER"
            "CMAKE_CXX_COMPILER_LAUNCHER"
          ]
          ++ lib.optionals isDarwin [
            "CMAKE_OBJC_COMPILER_LAUNCHER"
            "CMAKE_OBJCXX_COMPILER_LAUNCHER"
          ]
        ) (_: pkgs.local.sccache.meta.mainProgram)
        // {
          CTCACHE_DIR = "${xdg.cacheHome}/ctcache";
          CTCACHE_LOCAL = "1";
          CTCACHE_HASH_INCLUDED_FILES = "1";
          CTCACHE_NO_LOCAL_STATS = "1";
          CTCACHE_SAVE_OUTPUT = "1";
          CTCACHE_STRIP_SRC = "1";
          SCCACHE_ALLOW_INCREMENTAL = "1";
          SCCACHE_BASEDIRS_GIT_ROOT = "1";
          SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS = "CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH";
          SCCACHE_CACHE_PROC_MACROS = "1";
          SCCACHE_CONF = "${configHome}/config";
          SCCACHE_MAX_FRAME_LENGTH = "4294967295";
        }
        // lib.optionalAttrs isDarwin {
          SCCACHE_CACHE_MULTIARCH = "1";
        };
      home.file."${configHome}/config".source = (pkgs.formats.toml { }).generate "sccache.toml" {
        client_side_mode = true;
        cache.disk = {
          dir = "${xdg.cacheHome}/sccache";
          size = "64G";
        };
      };
    };
}
