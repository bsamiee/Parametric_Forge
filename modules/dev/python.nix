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

      # --- [PATHS] ----------------------------------------------------------------------

      history = "${xdg.stateHome}/python/history";

      # --- [PYTHON_APPS] ----------------------------------------------------------------

      ps = pkgs.python3Packages;
      toApp = ps.toPythonApplication;
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.directories."700" = [ (dirOf history) ];

      local.redeploy.cleaners.uv = {
        tier = "deep";
        command = ''
          env -u UV_CACHE_DIR ${lib.getExe config.programs.uv.package} \
            --directory ${lib.escapeShellArg config.home.homeDirectory} cache prune
        '';
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (pythonFor pkgs)
        pkgs.local.ruff
        pkgs.local.ty
        (toApp ps.trafilatura)
        (if isDarwin then pkgs.local.uv-tools else pkgs.local.uv-tools.headless)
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
        RUFF_CACHE_DIR = "${xdg.cacheHome}/ruff";
        PYTHON_HISTORY = history;
      };

      programs.uv = {
        enable = true;
        package = pkgs.local.uv;
      };
    };
}
