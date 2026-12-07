{
  pkgs,
}:
pkgs.zsh-you-should-use.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [ ./terminfo.patch ];
  postPatch = "";
  passthru = removeAttrs (old.passthru or { }) [ "updateScript" ];
})
