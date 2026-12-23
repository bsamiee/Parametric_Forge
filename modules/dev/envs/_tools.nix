{ lib }:
{
  pkgs,
  exists,
  file,
  relative,
  pins,
  grammars,
  lintHome,
  hk,
  root,
  cacheRoot,
  abiOf,
  uvCache,
}:
{
  packages,
  languages,
  variables,
}:
let
  find = name: lib.findFirst (package: lib.getName package == name) null packages;
  has = name: find name != null;
  emscripten = find "emscripten";

  # --- [AST_GREP] -----------------------------------------------------------------------

  libraries = lib.filter lib.isList (
    builtins.split "([^[:space:]]+)/([A-Za-z0-9_-]+)[.]so" (
      lib.optionalString (exists "sgconfig.yml") (builtins.readFile (file "sgconfig.yml"))
    )
  );
  regenerated = lib.mapAttrs' (
    name: _:
    let
      language = lib.removeSuffix ".js" name;
      upstream = pkgs.tree-sitter.grammars."tree-sitter-${language}";
    in
    lib.nameValuePair language (
      (pkgs.tree-sitter.buildGrammar {
        inherit language;
        inherit (upstream) version src;
      }).overrideAttrs
        (old: {
          nativeBuildInputs = old.nativeBuildInputs ++ [
            pkgs.tree-sitter
            pkgs.local.nodejs
          ];
          preBuild = "tree-sitter generate -o src ${lib.escapeShellArg "${grammars + "/${name}"}"}";
        })
    )
  ) (lib.optionalAttrs (grammars != null) (builtins.readDir grammars));
  released = lib.mapAttrs' (
    name: pin:
    let
      language = lib.removePrefix "tree-sitter-" name;
    in
    lib.nameValuePair language (
      pkgs.tree-sitter.buildGrammar {
        inherit language;
        inherit (pin) version;
        src = pkgs.fetchzip {
          inherit (pin) url hash;
          stripRoot = false;
        };
      }
    )
  ) (lib.filterAttrs (name: _: lib.hasPrefix "tree-sitter-" name) pins);
  libraryDir = lib.head (lib.head libraries);
  languageLibraries = pkgs.linkFarm "ast-grep-grammars" (
    lib.genAttrs' (lib.unique (map lib.last libraries)) (
      language:
      lib.nameValuePair "${language}.so" "${
        regenerated.${language} or released.${language}
          or pkgs.tree-sitter-grammars."tree-sitter-${language}"
      }/parser"
    )
  );
in
lib.optional hk { packages = [ pkgs.local.hk ]; }
++
  lib.optional
    (
      languages.python != null
      || lib.any has [
        "ruff"
        "powershell"
      ]
    )
    {
      links.".cache/lint" = "${lintHome}/.config";
    }
++ lib.optional (has "ast-grep") (
  {
    route_watches = [ "sgconfig.yml" ] ++ lib.optional (grammars != null) (relative grammars);
  }
  // lib.optionalAttrs (libraries != [ ]) {
    variables.AST_GREP_TRUST_DIR = "${root}/${libraryDir}";
    setup.ast-grep = ''
      mkdir -p -- "$AST_GREP_TRUST_DIR" && cd -- "$AST_GREP_TRUST_DIR"
      ln -sfn ${languageLibraries} grammars
      ln -sf grammars/*.so .
      ${lib.getExe pkgs.jq} -cn --arg config "${root}/sgconfig.yml" '[$config]' >trusted-configs.json
    '';
  }
)
++ lib.optional (emscripten != null) {
  caches.EM_CACHE = {
    dir = "${cacheRoot}/emscripten";
    key = baseNameOf emscripten.outPath;
    retire = ''rm -rf -- "$1"'';
  };
}
++ lib.optional (languages.python == null && has "uv") {
  caches = uvCache (find "uv") variables (abiOf { });
}
