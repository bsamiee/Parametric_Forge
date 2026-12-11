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

      local.maintenance.tasks.uv = ''
        ${lib.getExe config.programs.uv.package} cache prune || status=$?
      '';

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

      programs.uv.enable = true;
    };
}
