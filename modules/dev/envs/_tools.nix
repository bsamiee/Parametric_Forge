# Tool rows a project config file or slice package turns on: on-demand hk CLI, the lint baseline, ast-grep custom
# languages, the emscripten cache
{ lib }:
{
  pkgs,
  exists,
  file,
  pins,
  grammars,
  lintHome,
  hk,
  root,
}:
{ packages, languages }:
let
  find = name: lib.findFirst (package: lib.getName package == name) null packages;
  has = name: find name != null;
  # One cache folder per emscripten store path, as nixpkgs drops the sanity check clearing a cache another release built
  emscriptenCache = lib.mapNullable (
    package: "${root}/.cache/emscripten/${baseNameOf package.outPath}"
  ) (find "emscripten");

  # --- [AST_GREP] -----------------------------------------------------------------------

  # sgconfig.yml libraryPath entries `<dir>/<language>.so` name each custom language and the directory holding it
  libraries = lib.filter lib.isList (
    builtins.split "([^[:space:]]+)/([A-Za-z0-9_-]+)[.]so" (
      lib.optionalString (exists "sgconfig.yml") (builtins.readFile (file "sgconfig.yml"))
    )
  );
  # Grammar source `<language>.js` regenerates the nixpkgs grammar; a pinned release wins over the nixpkgs build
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
          preBuild = "tree-sitter generate -o src ${lib.escapeShellArg "${grammars}/${name}"}";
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
# hk evaluates its configuration through the pkl CLI (invoked on-demand, zero git hooks installed)
lib.optional hk {
  packages = [
    pkgs.local.hk
    pkgs.local.pkl
  ];
}
# Python and PowerShell linters read the baseline of the locked platform revision at `.cache/lint`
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
      # CI links the baseline from here, as it runs no setup step
      variables.LINT_HOME = "${lintHome}";
      roots.lint-home = lintHome;
      setup.lint = "mkdir -p .cache && ln -sfn dev-roots/lint-home .cache/lint-home && ln -sfn lint-home/.config .cache/lint";
    }
# ast-grep trust command requires a TTY, even for approved paths
++ lib.optional (has "ast-grep" && libraries != [ ]) {
  variables.AST_GREP_TRUST_DIR = "${root}/${libraryDir}";
  roots.ast-grep-grammars = languageLibraries;
  setup.ast-grep = ''
    mkdir -p -- "$AST_GREP_TRUST_DIR" && cd -- "$AST_GREP_TRUST_DIR"
    ln -sfn ${languageLibraries} grammars
    ln -sf grammars/*.so .
    ${lib.getExe pkgs.jq} -cn --arg config "${root}/sgconfig.yml" '[$config]' >trusted-configs.json
  '';
}
# emcc builds system libraries into EM_CACHE on first use, and setup deletes the folders of replaced releases
++ lib.optional (emscriptenCache != null) {
  variables = {
    EM_CACHE = emscriptenCache;
  }
  // lib.optionalAttrs (has "sccache") {
    EM_COMPILER_WRAPPER = "sccache";
  };
  setup.emscripten = ''
    mkdir -p -- "$EM_CACHE"
    ${lib.getExe pkgs.fd} --max-depth 1 --hidden --no-ignore --exclude "''${EM_CACHE##*/}" . "''${EM_CACHE%/*}" -X rm -rf --
  '';
}
