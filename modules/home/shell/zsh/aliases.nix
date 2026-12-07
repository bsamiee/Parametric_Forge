{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
    in
    {
      programs.zsh = {
        # --- [ALIASES] ------------------------------------------------------------------
        shellAliases = {
          mkdir = "mkdir -pv";
          cl = "clear";
          load =
            if isDarwin then
              "/usr/bin/top -l 2 -n 12 -o cpu -stats pid,command,cpu,mem,state | tail -n 24"
            else
              "ps -eo pid,comm,pcpu,pmem,stat --sort=-pcpu | head -n 13";
          memhog = ''ps -axo rss=,comm= | gawk '{k=$1; sub(/^ *[0-9]+ +/,""); sub(/.*\//,""); m[$0]+=k} END {PROCINFO["sorted_in"]="@val_num_desc"; for (c in m) { printf "%7d MB  %s\n", m[c]/1024, c; if (++i == 20) break }}' '';
          dfi = "dua i";
          envs = "env | sort";
          awake = if isDarwin then "caffeinate -dims" else "systemd-inhibit --what=idle:sleep sleep infinity";
        };

        # --- [FUNCTIONS] ----------------------------------------------------------------
        siteFunctions.agy = ''
          (( $# )) || set -- --remote-control
          command agy "$@"
        '';
      };
    };
}
