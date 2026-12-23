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

      local.redeploy.cleaners.uv = ''
        for cache in ${lib.escapeShellArg xdg.cacheHome}/{uv,uv-abi/*}; do
          [[ $cache == */uv ]] || ${lib.getExe pkgs.ripgrep} --quiet --fixed-strings "$cache" ${lib.escapeShellArg xdg.cacheHome}/flakenv && verb=prune || verb=clean
          [[ ! -d $cache ]] || ${lib.getExe config.programs.uv.package} --directory ${lib.escapeShellArg config.home.homeDirectory} \
            --cache-dir "$cache" cache "$verb"
        done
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
        PYTHON_HISTORY = history;
      };

      programs.uv = {
        enable = true;
        package = pkgs.local.uv;
        settings = {
          preview = true;
          python-preference = "system";
        };
      };

      programs.ruff = {
        enable = true;
        package = pkgs.local.ruff;
        settings = self.lib.lint.ruff // {
          cache-dir = "${xdg.cacheHome}/ruff";
        };
      };
      programs.ty = {
        enable = true;
        package = pkgs.local.ty;
        settings = self.lib.lint.ty;
      };
    };
}
