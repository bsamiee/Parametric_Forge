{
  fetchpatch,
  pkgs,
}:
(pkgs.svgo.override { nodejs = pkgs.nodejs_latest; }).overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [
    (fetchpatch {
      url = "https://github.com/svg/svgo/commit/7b0c68659bcd687de2387578eebe7ad6b834ab7c.patch";
      hash = "sha256-DjjO5OVeNXiTOhJFsa7Ymdf4NE244aWsWEqQg++J06s=";
    })
    (fetchpatch {
      url = "https://github.com/svg/svgo/commit/31194fb4b3b592d7a65956f8f3b343b9fd6b80a6.patch";
      hash = "sha256-Ogue9B88TXEIAJYxNh85SXJ0wlLTmg0YFci9E7eBo8Q=";
    })
  ];
})
