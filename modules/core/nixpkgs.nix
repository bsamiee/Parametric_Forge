{
  inputs,
  self,
  ...
}:
let
  rawOverlay = import ../../overlays/releases.nix;
  manifest = import ../../overlays/manifest.nix;
in
{
  flake.overlays.default =
    final: prev:
    if prev.stdenv.hostPlatform.isDarwin then
      rawOverlay final prev
    else
      let
        inherit (prev) lib;
        system = prev.stdenv.hostPlatform.system;
        raw = rawOverlay final prev;
        unavailable =
          name: row:
          prev.runCommandLocal "${name}-unavailable" {
            meta = {
              inherit (row) description homepage;
              license = lib.licenses.${row.license};
              platforms = builtins.attrNames row.assets;
            }
            // lib.optionalAttrs (row ? mainProgram) { inherit (row) mainProgram; };
          } "exit 1";
        missing =
          manifest.packages
          |> lib.filterAttrs (_: row: !(row.assets ? ${system}))
          |> lib.mapAttrs unavailable;
      in
      {
        local = raw.local.overrideScope (_: _: missing);
      };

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
