{ config, lib, ... }:
let

  # --- [FORMATTER] ----------------------------------------------------------------------

  root = ../..;
  excludedExtensions = [
    "jq"
    "md"
  ];
  generatedVersions = ../../.github/actions/nix-env/versions.json;
  formatSrc = lib.fileset.toSource {
    inherit root;
    fileset = lib.fileset.difference root (
      lib.fileset.unions [
        # Keep .editorconfig in the formatter input for the tools that use it.
        ../../.gitattributes
        ../../.gitignore
        ../../LICENSE
        generatedVersions
        (lib.fileset.fileFilter (
          f:
          f.name == "pnpm-lock.yaml"
          || lib.any f.hasExt (
            excludedExtensions
            ++ [
              "diff"
              "lock"
              "patch"
            ]
          )
        ) root)
        ../../modules/macos/Casks
      ]
    );
  };
  treefmtArgs = pkgs: {
    enableRustfmt = true;
    extraRuntimeInputs = [
      pkgs.rubyfmt
      pkgs.shfmt
    ];
    extraFormatters.rubyfmt = {
      command = "rubyfmt";
      options = [
        "--fail-fast"
        "--in-place"
      ];
      stdin-options = [
        "--stdin-filepath"
        "$path"
      ];
      includes = [ "*.rb" ];
    };
    extraFormatters.shfmt = {
      command = "shfmt";
      options = [ "-w" ];
      stdin-options = [
        "--filename"
        "$path"
      ];
      includes = [ "*.sh" ];
    };
    statixDisabled = (lib.importTOML ../../statix.toml).disabled;
    excludes = map (ext: "*.${ext}") excludedExtensions ++ [
      ".editorconfig"
      (lib.removePrefix "${toString root}/" (toString generatedVersions))
      "modules/macos/Casks/*.rb"
    ];
  };
in
{
  perSystem =
    { pkgs, ... }:
    let
      wrapper = config.flake.lib.mkTreefmt pkgs (treefmtArgs pkgs);
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      formatter = wrapper;
      checks.treefmt = wrapper.check formatSrc;
    };
}
