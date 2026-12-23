{
  fetchFromGitHub,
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
    substituteInPlace src/ctcache/clang_tidy_cache.py \
      --replace-fail '".hpp", ".cxx"]' '".hpp", ".cxx", ".m", ".mm"]'
  '';
  env.SETUPTOOLS_SCM_PRETEND_VERSION = "1.2.0";
  build-system = [ python3Packages.setuptools-scm ];
  dependencies = [
    python3Packages.flask
    python3Packages.requests
  ];
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
  meta = {
    description = "Cache for clang-tidy static analysis results";
    homepage = "https://github.com/matus-chochlik/ctcache";
    mainProgram = "clang-tidy-cache";
  };
}
