{
  inputs,
  self,
  ...
}:
{
  flake.overlays.default = import ./_releases.nix;

  perSystem =
    { system, ... }:
    {
      _module.args.pkgs = import inputs.nixpkgs {
        inherit system;
        overlays = [ self.overlays.default ];
        config.allowUnfree = true;
      };
    };
}
