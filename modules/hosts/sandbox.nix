{ lib, self, ... }:
{

  # --- [SANDBOX] ------------------------------------------------------------------------

  local.hosts.sandbox = {
    kind = "nixos-vm";
    profile = "sandbox";
    user = "bardiasamiee";
    os = [ { system.stateVersion = "26.11"; } ];
    hm = [ { home.stateVersion = "26.11"; } ];
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.packages.aarch64-darwin.vm-sandbox = lib.addMetaAttrs {
    hydraPlatforms = [ ];
  } self.nixosConfigurations.sandbox.config.system.build.vm;
}
