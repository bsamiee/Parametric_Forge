{ self, ... }:
{
  # --- [SANDBOX] ------------------------------------------------------------------------
  local.hosts.sandbox = {
    kind = "nixos-vm";
    profile = "sandbox";
    user = "bardiasamiee";
    os = [ { system.stateVersion = "26.11"; } ];
    hm = [ { home.stateVersion = "26.11"; } ];
  };

  # --- [VM_RUNNER] ----------------------------------------------------------------------
  flake.packages.aarch64-darwin.vm-sandbox = self.nixosConfigurations.sandbox.config.system.build.vm;
}
