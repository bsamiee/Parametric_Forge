{
  buildNpmPackage,
  lib,
  makeBinaryWrapper,
  nodejs,
}:
let

  # --- [MANIFEST] -----------------------------------------------------------------------

  # package.json pins the release the way mise's npm backend does, package-lock.json its dependency closure
  manifest = lib.importJSON ./package.json;
  entry = "lib/node_modules/@modelcontextprotocol/conformance/dist/index.js";
in

# --- [PACKAGE] --------------------------------------------------------------------------

buildNpmPackage {
  pname = manifest.name;
  inherit (manifest) version;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./package.json
      ./package-lock.json
    ];
  };
  npmDepsHash = "sha256-cPuJ9168J+2wieZ0RxHqqmDYOkk8CFtxSzkXQPq8UW0=";
  dontNpmBuild = true;
  nativeBuildInputs = [ makeBinaryWrapper ];
  installPhase = ''
    runHook preInstall
    mkdir -p "$out/lib"
    cp -r node_modules "$out/lib/"
    makeBinaryWrapper ${lib.getExe nodejs} "$out/bin/conformance" --add-flags "$out/${entry}"
    runHook postInstall
  '';
  meta = {
    description = "Model Context Protocol client and server conformance test suite";
    homepage = "https://github.com/modelcontextprotocol/conformance";
    license = lib.licenses.mit;
    mainProgram = "conformance";
  };
}
