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
        declare -A live=( [${lib.escapeShellArg uvCache}]=1 )
        while IFS= read -r token; do
          live[${lib.escapeShellArg "${xdg.cacheHome}/"}$token]=1
        done < <(
          for root in /nix/var/nix/gcroots/auto/*; do
            [[ -L $root ]] && readlink "$root" || :
          done |
            ${lib.getExe pkgs.jq} -Rr 'select(test("/\\.cache/${flakenv.meta.mainProgram}/[^/]+/shell$")) | "\(.)/activate"' |
            while IFS= read -r activate; do
              [[ -r $activate ]] || continue
              ${lib.getExe pkgs.ripgrep} --no-filename --only-matching 'uv-abi/[0-9a-f]+' "$activate" || :
            done | ${lib.getExe' pkgs.coreutils "sort"} -u
        )
        wait "$!" || exit
        for cache in ${lib.escapeShellArg uvCache} ${lib.escapeShellArg "${xdg.cacheHome}/uv-abi"}/*; do
          [[ -d $cache ]] || continue
          [[ -v 'live[$cache]' ]] || { rm -rf -- "$cache"; continue; }
          ${lib.getExe config.programs.uv.package} --directory ${lib.escapeShellArg config.home.homeDirectory} \
            --cache-dir "$cache" cache prune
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
