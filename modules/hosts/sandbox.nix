{ self, withSystem, ... }:
{
  local.hosts.sandbox = {
    kind = "nixos-vm";
    profile = "sandbox";
    system = "aarch64-linux";
    user = "bardiasamiee";
    extraOsModules = [
      { virtualisation.host.pkgs = withSystem "aarch64-darwin" ({ pkgs, ... }: pkgs); }
    ];
  };

  flake.packages.aarch64-darwin.vm-sandbox = self.nixosConfigurations.sandbox.config.system.build.vm;
}
