{
  fetchCrate,
  lib,
  rustPlatform,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "svg_to_ico";
  version = "1.3.1";
  src = fetchCrate {
    inherit (finalAttrs) pname version;
    hash = "sha256-lfR0M42mHmYuAnq7MsaqFGcDHjvfWYkimwGEh8rWOjs=";
  };
  cargoHash = "sha256-zNHpEyISPn3SGBK0LFmkfYgnzziiXG5D+gKRHHdKwCI=";
  doCheck = false;
  passthru = {
    ciWeight = 4;
    nixUpdate = [ ];
  };
  meta = {
    description = "Convert SVG images into multi-resolution ICO icons";
    homepage = "https://github.com/Ortham/svg_to_ico";
    license = lib.licenses.mit;
    mainProgram = "svg_to_ico";
  };
})
