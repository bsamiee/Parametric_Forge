{ pythonFor, self, ... }:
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

      local.redeploy.cleaners.uv.command = ''
        env -u UV_CACHE_DIR ${lib.getExe config.programs.uv.package} \
          --directory ${lib.escapeShellArg config.home.homeDirectory} cache prune
      '';

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (pythonFor pkgs)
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
        RUFF_CACHE_DIR = "${xdg.cacheHome}/ruff";
        PYTHON_HISTORY = history;
      };

      # A Nix interpreter serves each request it satisfies; uv downloads only versions Nix leaves out, while project shells refuse downloads
      programs.uv = {
        enable = true;
        package = pkgs.local.uv;
        settings = {
          preview = true;
          python-preference = "system";
        };
      };

      # Project ruff configurations extend this lint baseline, and ty merges it beneath project settings
      programs.ruff = {
        enable = true;
        package = pkgs.local.ruff;
        settings = self.lib.lint.ruff;
      };
      programs.ty = {
        enable = true;
        package = pkgs.local.ty;
        settings = self.lib.lint.ty;
      };
    };
}
