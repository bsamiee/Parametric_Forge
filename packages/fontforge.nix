{
  fetchpatch2,
  pkgs,
}:
pkgs.fontforge.overrideAttrs (
  _finalAttrs: old: {
    patches = (old.patches or [ ]) ++ [
      (fetchpatch2 {
        url = "https://github.com/fontforge/fontforge/commit/fbc4114e1af657b0889f78d24f70c4d56937d189.patch";
        hash = "sha256-7Q+Bz38CSCnxQ0FCUcnzrEHpiqGb0sydR7oxbUihszY=";
      })
      (fetchpatch2 {
        url = "https://github.com/fontforge/fontforge/commit/763b8fc6d05815282b83f9668d23cd2fe58e310a.patch";
        hash = "sha256-s655PNlqeuRgs2MG5O2A6NbOPIGW3E5KAN/R+B9vij0=";
      })
    ];
    passthru = (old.passthru or { }) // {
      ciWeight = 8;
    };
  }
)
