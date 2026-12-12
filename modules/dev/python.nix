{ pythonFor, ... }:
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
      inherit (config) xdg;
      inherit (config.local) cacheBase;

      # --- [PYTHON_APPS] ----------------------------------------------------------------

      ps = pkgs.python3Packages;
      toApp = ps.toPythonApplication;
      fontmakeApp = toApp (
        ps.fontmake.overridePythonAttrs (old: {
          dependencies = old.dependencies ++ old.optional-dependencies.pathops;
        })
      );
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners.uv = {
        tier = "deep";
        command = "UV_CACHE_DIR=${lib.escapeShellArg "${cacheBase}/uv"} ${lib.getExe config.programs.uv.package} cache prune";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (pythonFor pkgs)
        pkgs.ruff
        pkgs.ty
        (toApp ps.trafilatura)
        (if isDarwin then pkgs.local.uv-tools else pkgs.local.uv-tools.headless)
      ]
      ++ lib.optionals isDarwin [
        (toApp ps.afdko)
        fontmakeApp
        (toApp ps.glyphslib)
        (toApp ps.hyperglot)
        (toApp ps.nanoemoji)
        (toApp ps.psd-tools)
        (toApp ps.youseedee)
      ];

      # --- [UV] -------------------------------------------------------------------------

      home.sessionVariables = {
        UV_CACHE_DIR = "${cacheBase}/uv";
        RUFF_CACHE_DIR = "${xdg.cacheHome}/ruff";
        PYTHON_HISTORY = "${xdg.stateHome}/python/history";
      };

      programs.uv.enable = true;
    };
}
