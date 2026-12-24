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
      inherit (pkgs.local) flakenv;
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
        local cache verb
        local -a held=()
        declare -A live=()
        mapfile -t held < <(
          readlink /nix/var/nix/gcroots/auto/* |
            ${lib.getExe pkgs.jq} -Rr 'capture("^(?<root>.+)/\\.cache/${flakenv.meta.mainProgram}/(?<shell>[^/]+)/(shell|native-[0-9]+-link)$") | "\(.root)\t\(.shell)"' |
            parallel --colsep '\t' ${lib.getExe flakenv} exec --root '{1}' --dev-shell '{2}' -- printenv UV_CACHE_DIR
        )
        for cache in ${lib.escapeShellArg uvCache} "''${held[@]}"; do live[$cache]=1; done
        for cache in ${lib.escapeShellArg uvCache} ${lib.escapeShellArg xdg.cacheHome}/uv-abi/*; do
          [[ -d $cache ]] || continue
          [[ -v live[$cache] ]] && verb=prune || verb=clean
          ${lib.getExe config.programs.uv.package} --directory ${lib.escapeShellArg config.home.homeDirectory} \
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
