{ config, lib, ... }:
let

  # --- [FORMATTER] ----------------------------------------------------------------------

  root = ../..;
  formatSrc = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.difference root (
      lib.fileset.unions [
        # Keep ../../.editorconfig in formatSrc so stylua and oxfmt inside checks.treefmt read repo indent/line settings
        ../../.gitattributes
        ../../.gitignore
        ../../LICENSE
        (lib.fileset.fileFilter (
          f:
          f.name == ".envrc"
          || f.name == "pnpm-lock.yaml"
          || f.name == "package-lock.json"
          || lib.any f.hasExt [
            "diff"
            "jq"
            "lock"
            "md"
            "patch"
          ]
        ) root)
        ../../.github/actions/nix-env/dist
        ../../modules/macos/Casks
      ]
    );
  };
  treefmtArgs = {
    enableRustfmt = true;
    statixDisabled = (lib.importTOML ../../statix.toml).disabled;
    excludes = [
      ".editorconfig"
      "*.jq"
      "*.md"
      ".github/actions/nix-env/dist/*"
      ".github/actions/nix-env/package-lock.json"
      ".github/workflows/actions.lock"
      "modules/macos/Casks/*.rb"
    ];
  };
in
{
  perSystem =
    { pkgs, ... }:
    let
      wrapper = config.flake.lib.mkTreefmt pkgs treefmtArgs;
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      formatter = wrapper;
      checks.treefmt = wrapper.check formatSrc;
    };
}
