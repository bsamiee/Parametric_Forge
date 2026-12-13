{
  config,
  inputs,
  lib,
  ...
}:
let
  flakeCfg = config;
  wlib = inputs.nix-wrapper-modules.lib;

  # --- [WRAPPER_BASE] -------------------------------------------------------------------

  binaryBase =
    { pkgs, lib, ... }:
    {
      options.pkgs = lib.mkOption {
        apply =
          p:
          p
          // {
            stdenv = p.stdenvNoCC;
            inherit (p.buildPackages) lndir gnused remarshal;
          };
      };
      config = {
        wrapperImplementation = lib.mkDefault "binary";
        filesToPatch = lib.mkDefault [ ];
        sourceStdenv = lib.mkDefault false;
        drv = {
          preferLocalBuild = lib.mkDefault true;
          strictDeps = lib.mkDefault true;
        };
        wrapperFunction = lib.mkDefault (
          args:
          let
            assertBinarySafe =
              cfg:
              let
                shellOnly = lib.filter (name: (cfg.${name} or [ ]) != [ ]) [
                  "runShell"
                  "prefixContent"
                  "suffixContent"
                ];
              in
              lib.assertMsg ((cfg.wrapperImplementation or null) != "binary" || shellOnly == [ ])
                "wrapper `${cfg.binName or "?"}` sets shell-only options (${lib.concatStringsSep ", " shellOnly}) under wrapperImplementation = \"binary\"";
            checkedConfigs = [
              args.config
            ]
            ++ lib.filter (v: v.enable or false) (lib.attrValues (args.config.wrapperVariants or { }));
          in
          assert lib.all assertBinarySafe checkedConfigs;
          wlib.makeWrapper.wrapAll (args // { inherit (pkgs.buildPackages) callPackage; })
        );
      };
    };

  pkgForOf =
    pkgs: name:
    if
      (pkgs.local or { }) ? ${name} && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.${name}
    then
      pkgs.local.${name}
    else
      pkgs.${name};

  # Format serializer delegating to nixpkgs pkgs.formats (jq/json2x for JSON/TOML, remarshal for YAML)
  formatFile =
    format: pkgs: name: value:
    (pkgs.formats.${format} { }).generate name value;

  # Self-contained exported wrapper module: evaluable externally via .wrap with zero site closure capture
  exportModule =
    mod:
    wlib.wrapModule (
      { config, lib, ... }:
      {
        imports = [
          binaryBase
          mod
        ];
        _module.args = {
          formatFile = lib.mkDefault formatFile;
          pkgFor = lib.mkDefault (pkgForOf config.pkgs);
          wrapped = lib.mkDefault (
            config.pkgs.wrapped or (lib.fix (self: wrapPackages config.pkgs { _module.args.wrapped = self; }))
          );
          manifest = lib.mkDefault flakeCfg.local.manifest;
          theme = lib.mkDefault flakeCfg.local.theme;
          typography = lib.mkDefault flakeCfg.local.typography;
          zellij = lib.mkDefault flakeCfg.local.zellij;
          mkChords = lib.mkDefault flakeCfg._module.args.mkChords;
        };
      }
    );

  exportedModules = lib.mapAttrs (_: exportModule) config.local.wrappers;

  # Standalone wrapper modules share the same package set when one wrapper depends on another.
  wrapPackages =
    pkgs: args: lib.mapAttrs (_: mod: mod.wrap ({ inherit pkgs; } // args)) exportedModules;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.wrappers = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.deferredModule;
    default = { };
    description = "Self-contained binary wrapper modules parameterized over flake-level options.";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    lib.wrapperModules = exportedModules;
    overlays.wrappers = final: prev: {
      wrapped =
        if !(prev ? makeScopeWithSplicing') then
          { }
        else
          prev.makeScopeWithSplicing' {
            otherSplices = final.generateSplicesForMkScope "wrapped";
            f = _: wrapPackages final { };
          };
    };
  };

  config.perSystem =
    { pkgs, ... }:
    {
      legacyPackages.wrapped = lib.filterAttrs (
        _: drv: lib.isDerivation drv && lib.meta.availableOn pkgs.stdenv.hostPlatform drv
      ) pkgs.wrapped;
    };
}
