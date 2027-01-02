{ toolchainsFor, ... }:
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit ((toolchainsFor pkgs).python) nativeCache;
      inherit (config) xdg;

      # --- [PATHS] ----------------------------------------------------------------------

      history = "${xdg.stateHome}/python/history";
      uvCache = "${xdg.cacheHome}/uv";

      # --- [PYTHON_APPS] ----------------------------------------------------------------

      ps = pkgs.python3Packages;
      toApp = ps.toPythonApplication;
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.directories."700" = [ (dirOf history) ];

      local.redeploy.cleaners.uv = ''
        shopt -s nullglob
        for cache in ${lib.escapeShellArg uvCache} ${lib.escapeShellArg "${xdg.cacheHome}/${nativeCache}"}/*; do
          [[ -d $cache && ! -L $cache ]] || continue
          [[ $cache == ${lib.escapeShellArg uvCache} || -d ${builtins.storeDir}/''${cache##*/} ]] && action=prune || action=clean
          ${lib.getExe config.programs.uv.package} --directory ${lib.escapeShellArg config.home.homeDirectory} \
            --cache-dir "$cache" cache "$action"
          [[ $action != clean ]] || rm -rf -- "$cache"
        done
      '';

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (
          if isDarwin then
            pkgs.local.python
          else
            pkgs.local.python.buildEnv.override {
              makeWrapperArgs = [
                "--prefix LD_LIBRARY_PATH : ${
                  lib.makeLibraryPath [
                    pkgs.stdenv.cc.cc
                    pkgs.zlib
                  ]
                }"
              ];
            }
        )
        (toApp ps.trafilatura)
        pkgs.local.uv-tools
      ]
      ++ lib.optionals isDarwin (
        map toApp (
          with ps;
          [
            afdko
            (fontmake.overridePythonAttrs (old: {
              dependencies = old.dependencies ++ old.optional-dependencies.pathops;
            }))
            glyphslib
            hyperglot
            nanoemoji
            psd-tools
            youseedee
          ]
        )
      );

      # --- [UV] -------------------------------------------------------------------------

      home.sessionVariables = {
        PYTHON_HISTORY = history;
        UV_CACHE_DIR = uvCache;
        UV_PYTHON_PREFERENCE = "only-system";
      };

      programs.uv = {
        enable = true;
        package = pkgs.local.uv;
        settings.python-preference = "only-system";
      };

      programs.ruff = {
        enable = true;
        package = pkgs.local.ruff;
        settings.cache-dir = "${xdg.cacheHome}/ruff";
      };
      programs.ty = {
        enable = true;
        package = pkgs.local.ty;
      };
    };
}
