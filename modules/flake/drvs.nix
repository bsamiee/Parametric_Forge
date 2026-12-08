{
  config,
  lib,
  mkDeployNode,
  mkHost,
  self,
  ...
}:
let

  # --- [DRV_PATHS] ----------------------------------------------------------------------

  drvPathOf = drv: builtins.unsafeDiscardStringContext drv.drvPath;
  # Each host drops configurationRevision, since every commit and edit moves it and with it every toplevel
  drvPathsOf = lib.concatMapAttrs (
    name: configuration:
    let
      cfg = configuration.extendModules {
        modules = [ { system.configurationRevision = lib.mkForce null; } ];
      };
      inherit (cfg.config.local) host;
    in
    {
      ${name} = drvPathOf cfg.config.system.build.toplevel;
    }
    // lib.optionalAttrs host.isVps {
      "${name}-deploy" = drvPathOf (mkDeployNode host cfg).profiles.system.path;
    }
  );
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  # ci.nix and this module each add one pure data output to lib
  options.flake.lib = lib.mkOption { type = lib.types.lazyAttrsOf lib.types.raw; };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.lib.drvPaths = {
    hosts = drvPathsOf (self.darwinConfigurations // self.nixosConfigurations);
    probes = drvPathsOf (lib.mapAttrs (_: mkHost) config.local.probes);
    packages = lib.genAttrs config.systems (
      system: lib.mapAttrs (_: drvPathOf) self.packages.${system}
    );
    devShells = lib.genAttrs config.systems (
      system: lib.mapAttrs (_: drvPathOf) self.devShells.${system}
    );
  };
}
