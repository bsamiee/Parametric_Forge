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
        local checkout dir cache verb
        local -a shells=()
        declare -A live=()
        for checkout in ${lib.escapeShellArg xdg.cacheHome}/flakenv/*; do
          [[ -L $checkout/root && -d $checkout/root ]] || continue
          shells=("$checkout"/*/shell.json)
          (( ''${#shells[@]} )) || continue
          while IFS= read -r dir; do
            [[ -z $dir ]] || live[$dir]=1
          done < <(${lib.getExe pkgs.jq} -r '.shell.variables.UV_CACHE_DIR // empty' "''${shells[@]}" 2>/dev/null || :)
        done
        for cache in ${lib.escapeShellArg uvCache} ${lib.escapeShellArg xdg.cacheHome}/uv-abi/*; do
          [[ -d $cache ]] || continue
          [[ $cache == ${lib.escapeShellArg uvCache} || -v live[$cache] ]] && verb=prune || verb=clean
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
        settings = {
          preview = true;
          python-preference = "only-system";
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
