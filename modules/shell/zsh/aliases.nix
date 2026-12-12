{
  flake.modules.homeManager.base =
    { lib, pkgs, ... }:
    let
      kernel = pkgs.stdenv.hostPlatform.parsed.kernel.name;
    in
    {

      # --- [ALIASES] --------------------------------------------------------------------

      programs.zsh.shellAliases = {

        # --- [SHELL]

        cl = "clear";
        envs = "env | sort";
        ls = "eza -la --header --no-user --time-style=relative";
        mkdir = "mkdir -pv";

        # --- [SYSTEM]

        awake =
          {
            darwin = "caffeinate -dims";
            linux = "systemd-inhibit --what=idle:sleep sleep infinity";
          }
          .${kernel};
        dfi = "dua i";
        ff = "fastfetch";
        load =
          {
            darwin = "/usr/bin/top -l 2 -n 12 -o cpu -stats pid,command,cpu,mem,state | tail -n 24";
            linux = "ps -eo pid,comm,pcpu,pmem,stat --sort=-pcpu | head -n 13";
          }
          .${kernel};
        memhog = ''ps -axo rss=,comm= | gawk '{k=$1; sub(/^ *[0-9]+ +/,""); sub(/.*\//,""); m[$0]+=k} END {PROCINFO["sorted_in"]="@val_num_desc"; for (c in m) { printf "%7d MB  %s\n", m[c]/1024, c; if (++i == 20) break }}' '';
        top = "btm";

        # --- [GIT]

        g = "git";
        gcm = "git commit -m";

        # --- [NIX]

        ndiff = "dix last";
        nparse = "nix-instantiate --parse";
        nrepl = "redeploy repl";
        ns = "nh search";
        nsd = "nh search options --scope=nix-darwin";
        nsh = "nh search options --scope=home-manager";
        nsi = "nh search issues";
        nsn = "nh search options --scope=nixpkgs";
        nso = "nh search options";
        nspr = "nh search prs";
      }
      // lib.mapAttrs (_: command: "git forgit ${command}") {

        # --- [FORGIT]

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

      # --- [FUNCTIONS] ------------------------------------------------------------------

      programs.zsh.siteFunctions = {
        agy = ''
          (( $# )) || set -- --remote-control
          command agy "$@"
        '';
        gwa = ''
          (( $# >= 2 )) && { git forgit worktree_add "$@"; return }
          local tree
          tree=$(git forgit worktree_add "$@") || return
          [[ -n $tree ]] || return 1
          builtin cd -- "$tree"
        '';
        gwt = ''
          (( $# )) && { git forgit worktree "$@"; return }
          local tree
          tree=$(git forgit worktree) || return
          [[ -n $tree ]] || return 1
          builtin cd -- "$tree"
        '';
        nw = ''
          nix-locate --at-root -w "/bin/''${1:?usage: nw <command>}" "''${@:2}"
        '';
      };

      # --- [COMPLETION] -----------------------------------------------------------------

      local.zsh.deferred.compdef = lib.hm.dag.entryAfter [
        "compinit"
        "carapace"
      ] "compdef '_as_if git worktree' gwt";
    };
}
