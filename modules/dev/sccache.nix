{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      program = pkgs.local.sccache.meta.mainProgram;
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

      home.sessionVariables = {
        CMAKE_C_COMPILER_LAUNCHER = program;
        CMAKE_CXX_COMPILER_LAUNCHER = program;
        RUSTC_WRAPPER = program;
        SCCACHE_ALLOW_INCREMENTAL = "1";
        SCCACHE_BASEDIRS_GIT_ROOT = "1";
        SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS = "CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH";
        SCCACHE_CACHE_PROC_MACROS = "1";
        SCCACHE_CONF = "${configHome}/config";
        SCCACHE_IGNORE_SERVER_IO_ERROR = "1";
        SCCACHE_MAX_FRAME_LENGTH = "4294967295";
      }
      // lib.optionalAttrs isDarwin {
        CMAKE_OBJC_COMPILER_LAUNCHER = program;
        CMAKE_OBJCXX_COMPILER_LAUNCHER = program;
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
