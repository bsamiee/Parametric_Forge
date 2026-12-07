{
  fetchurl,
  python3Packages,
  tesseract,
}:
python3Packages.ocrmypdf.override { inherit tesseract; }
|> (
  pkg:
  pkg.overridePythonAttrs (
    finalAttrs: old: {
      version = "17.14.2";
      src = fetchurl {
        url = "https://pypi.org/packages/source/o/ocrmypdf/ocrmypdf-${finalAttrs.version}.tar.gz";
        hash = "sha256-bcC+jbJwGQUMqRrDUbwLnwUj9EYBvQzWUEobF1BzHe4=";
      };
      build-system = [ python3Packages.hatchling ];
      pythonRelaxDeps = [ "pydantic" ];
      doCheck = false;
      meta = old.meta // {
        changelog = "https://github.com/ocrmypdf/OCRmyPDF/blob/v${finalAttrs.version}/docs/releasenotes/version17.md";
      };
      passthru.nixUpdate = [ ];
    }
  )
)
|> python3Packages.toPythonApplication
|> (
  pkg:
  pkg.overrideAttrs (old: {
    passthru = removeAttrs old.passthru [ "updateScript" ];
  })
)
