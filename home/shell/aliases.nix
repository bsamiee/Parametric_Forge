{ lib, ... }:
let
  groups = {
    files = [
      [
        "ls"
        "eza -la --header --no-user --time-style=relative"
      ]
      [
        "mkdir"
        "mkdir -pv"
      ]
    ];
    general = [
      [
        "cl"
        "clear"
      ]
      [
        "ff"
        "fastfetch"
      ]
    ];
    monitoring = [
      [
        "psc"
        "procs --sortd cpu"
      ]
      [
        "top"
        "btm"
      ]
      [
        "load"
        "/usr/bin/top -l 2 -n 12 -o cpu -stats pid,command,cpu,mem,state | tail -n 24"
      ]
      [
        "memhog"
        ''ps -axo rss=,comm= | awk '{n=$0; sub(/^ *[0-9]+ +/,"",n); sub(/.*\//,"",n); m[n]+=$1} END {for (c in m) printf "%7d MB  %s\n", m[c]/1024, c}' | sort -rn | head -n 20''
      ]
      [
        "dfi"
        "dua i"
      ]
    ];
    shell = [
      [
        "envs"
        "env | sort"
      ]
    ];
    git-daily = [
      [
        "g"
        "git"
      ]
      [
        "gcm"
        "git commit -m"
      ]
    ];
    git-forgit = [
      [
        "gaf"
        "git forgit add"
      ]
      [
        "gdf"
        "git forgit diff"
      ]
      [
        "glo"
        "git forgit log"
      ]
      [
        "grl"
        "git forgit reflog"
      ]
      [
        "gso"
        "git forgit show"
      ]
      [
        "grh"
        "git forgit reset_head"
      ]
      [
        "grsf"
        "git forgit restore"
      ]
      [
        "gcf"
        "git forgit checkout_file"
      ]
      [
        "gcff"
        "git forgit checkout_file_from_commit"
      ]
      [
        "gcb"
        "git forgit checkout_branch"
      ]
      [
        "gsw"
        "git forgit switch_branch"
      ]
      [
        "gcof"
        "git forgit checkout_commit"
      ]
      [
        "gct"
        "git forgit checkout_tag"
      ]
      [
        "gbdf"
        "git forgit branch_delete"
      ]
      [
        "grc"
        "git forgit revert_commit"
      ]
      [
        "gclean"
        "git forgit clean"
      ]
      [
        "gss"
        "git forgit stash_show"
      ]
      [
        "gsp"
        "git forgit stash_push"
      ]
      [
        "gcpf"
        "git forgit cherry_pick_from_branch"
      ]
      [
        "grbf"
        "git forgit rebase"
      ]
      [
        "gfu"
        "git forgit fixup"
      ]
      [
        "gsq"
        "git forgit squash"
      ]
      [
        "grw"
        "git forgit reword"
      ]
      [
        "gbl"
        "git forgit blame"
      ]
      [
        "gi"
        "git forgit ignore"
      ]
      [
        "gat"
        "git forgit attributes"
      ]
      [
        "gwd"
        "git forgit worktree_delete"
      ]
    ];
    macos = [
      [
        "awake"
        "caffeinate -dims"
      ]
    ];
    nix = [
      [
        "ns"
        "nix search nixpkgs"
      ]
      [
        "nw"
        "nix-locate -w"
      ]
      [
        "nparse"
        "nix-instantiate --parse"
      ]
    ];
  };
in
{
  programs.zsh.shellAliases = lib.listToAttrs (
    lib.concatMap (map (t: lib.nameValuePair (lib.elemAt t 0) (lib.elemAt t 1))) (lib.attrValues groups)
  );
}
