{ mkUserService, ... }:
{
  flake.modules.homeManager.darwin =
    { config, ... }:
    {

      # --- [USER_SERVICES] --------------------------------------------------------------

      imports = [
        (mkUserService {
          name = "menu-record";
          description = "Daily copy of the Biome menu-item stream into XDG state";
          argv = [
            config.local.host.shell
            "-fc"
            ''
              [[ -d "$1" && -r "$1" && -x "$1" ]] || { print -u2 -- "menu-record: source directory unavailable: $1"; exit 1; }
              /bin/mkdir -p "$2" && { files=("$1"/*(N.)); (( ! $#files )) || /bin/cp -p -- "$files[@]" "$2"/; } && /bin/rm -f -- "$2"/*(N.m+365)
            ''
            "menu-record"
            "${config.home.homeDirectory}/Library/Biome/streams/restricted/App.MenuItem/local"
            "${config.xdg.stateHome}/menu-record"
          ];
          daily = {
            hour = 13;
            minute = 10;
          };
          lowPriority = true;
        })
      ];
    };
}
