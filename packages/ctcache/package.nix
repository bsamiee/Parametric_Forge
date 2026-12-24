{
  fetchFromGitHub,
  lib,
  nix-update-script,
  python3Packages,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

python3Packages.buildPythonApplication {
  pname = "ctcache";
  version = "1.2.0-unstable-2026-12-17";
  pyproject = true;
  src = fetchFromGitHub {
    owner = "matus-chochlik";
    repo = "ctcache";
    rev = "311a479de1ef92d7f5547181c31fd856f8c6e7cd";
    hash = "sha256-VrD3dnTwWrRR204rJ2Ip2/hVVklw/bVXZiHKsyls8eM=";
  };
  postPatch = ''
    cp ${./replay.py} src/ctcache/replay.py
    substituteInPlace src/ctcache/clang_tidy_cache.py \
      --replace-fail 'return run_clang_tidy_cached(log, opts)' 'from ctcache.replay import replay; return replay(log, opts)' \
      --replace-fail "data={'data': data}" 'data=data' \
      --replace-fail 'if query.status_code != 200:' 'if not query.ok:'
  '';
  env.SETUPTOOLS_SCM_PRETEND_VERSION = "1.2.0";
  build-system = [ python3Packages.setuptools-scm ];
  nativeBuildInputs = [ python3Packages.pythonRelaxDepsHook ];
  pythonRemoveDeps = [ "flask" ];
  dependencies = [ python3Packages.requests ];
  makeWrapperArgs = [
    "--run"
    ''export CTCACHE_DIR="''${CTCACHE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/ctcache}"''
  ]
  ++ lib.concatLists (
    lib.mapAttrsToList
      (name: value: [
        "--set-default"
        "CTCACHE_${name}"
        value
      ])
      {
        HASH_INCLUDED_FILES = "1";
        LOCAL = "1";
        PORT = "443";
        PROTO = "https";
        SAVE_OUTPUT = "1";
        STRIP_SRC = "1";
      }
  );
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
  meta = {
    description = "Cache for clang-tidy static analysis results";
    homepage = "https://github.com/matus-chochlik/ctcache";
    mainProgram = "clang-tidy-cache";
  };
}
