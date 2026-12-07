{ lib, ... }:
let
  forgit = {
    gaf = "add";
    gdf = "diff";
    glo = "log";
    grl = "reflog";
    gso = "show";
    grh = "reset_head";
    grsf = "restore";
    gcf = "checkout_file";
    gcff = "checkout_file_from_commit";
    gcb = "checkout_branch";
    gsw = "switch_branch";
    gcof = "checkout_commit";
    gct = "checkout_tag";
    gbdf = "branch_delete";
    grc = "revert_commit";
    gclean = "clean";
    gss = "stash_show";
    gsp = "stash_push";
    gcpf = "cherry_pick_from_branch";
    grbf = "rebase";
    gfu = "fixup";
    gsq = "squash";
    grw = "reword";
    gbl = "blame";
    gi = "ignore";
    gat = "attributes";
    gwd = "worktree_delete";
  };
in
{
  programs.zsh = {
    siteFunctions.nw = ''
      nix-locate --at-root -w "/bin/''${1:?usage: nw <command>}" "''${@:2}"
    '';

    shellAliases =
      [
        {
          ls = "eza -la --header --no-user --time-style=relative";
          mkdir = "mkdir -pv";
          cl = "clear";
          ff = "fastfetch";
          top = "btm";
          load = "/usr/bin/top -l 2 -n 12 -o cpu -stats pid,command,cpu,mem,state | tail -n 24";
          memhog = ''ps -axo rss=,comm= | awk '{n=$0; sub(/^ *[0-9]+ +/,"",n); sub(/.*\//,"",n); m[n]+=$1} END {for (c in m) printf "%7d MB  %s\n", m[c]/1024, c}' | sort -rn | head -n 20'';
          dfi = "dua i";
          envs = "env | sort";
          g = "git";
          gcm = "git commit -m";
          awake = "caffeinate -dims";
          ns = "nh search";
          nso = "nh search options";
          nsd = "nh search options --scope=nix-darwin";
          nsh = "nh search options --scope=home-manager";
          nsi = "nh search issues";
          nspr = "nh search prs";
          nrepl = "nh darwin repl";
          ndiff = "dix last";
          nparse = "nix-instantiate --parse";
        }
        (lib.mapAttrs (_: cmd: "git forgit ${cmd}") forgit)
      ]
      |> lib.mergeAttrsList;
  };
}
