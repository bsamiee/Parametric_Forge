{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host theme user;
      inherit (theme) projections roles;
      git = projections.gitHex;

      # --- [SIGNING] --------------------------------------------------------------------
      trustedPrincipals = lib.unique [
        user.email
        user.personalEmail
        user.workEmail
      ];

      # --- [TEXTCONV] -------------------------------------------------------------------
      idmlText = pkgs.writeShellApplication {
        name = "idml-text";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.unzip
          pkgs.yq-go
        ];
        text = ''
          list=''${ unzip -Z1 "$1" | LC_ALL=C sort; }
          [[ -n $list ]] || exit 0
          mapfile -t members <<<"$list"
          for member in "''${members[@]}"; do
            printf '== %s\n' "$member"
            [[ $member != *.xml ]] || unzip -p "$1" "$member" | yq -p xml -o xml
          done
        '';
      };

      textconv = lib.optionalAttrs host.hasGui {
        pdf = {
          glob = "*.pdf";
          command = "${lib.getExe' (pkgFor "mupdf") "mutool"} draw -F txt -o -";
        };
        exif = {
          glob = "*.psd";
          command = lib.getExe pkgs.exiftool;
        };
        idml = {
          glob = "*.idml";
          command = lib.getExe idmlText;
        };
      };

      # --- [FORGIT] ---------------------------------------------------------------------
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
      forgitFzfOpts =
        lib.mapAttrs'
          (name: label: lib.nameValuePair "FORGIT_${name}_FZF_OPTS" "--border-label='[${label}]'")
          {
            ADD = "GIT ADD";
            DIFF = "GIT DIFF";
            LOG = "GIT LOG";
            RESET_HEAD = "GIT RESET";
            CHECKOUT_FILE = "GIT CHECKOUT";
            STASH = "GIT STASH";
            CHERRY_PICK = "GIT CHERRY-PICK";
            REBASE = "GIT REBASE";
            FIXUP = "GIT FIXUP";
          };
    in
    {
      programs = {
        # --- [GIT] ----------------------------------------------------------------------
        git = {
          enable = true;

          ignores = [
            ".DS_Store"
            ".claude/agent-memory-local/"
            ".claude/settings.local.json"
            ".claude/worktrees/"
          ];

          attributes = lib.mapAttrsToList (driver: row: "${row.glob} diff=${driver}") textconv;

          includes = lib.optional isDarwin {
            condition = "gitdir:${host.devRoot}/*/.git/modules/";
            contents.core.fsmonitor = true;
          };

          signing = {
            key = "key::${user.signingKey}";
            format = "ssh";
            signByDefault = host.has1PasswordApp;
            allowedSigners = lib.concatMapStrings (
              principal: "${principal} namespaces=\"git\" ${user.signingKey}\n"
            ) trustedPrincipals;
          }
          // lib.optionalAttrs host.has1PasswordApp {
            signer =
              if isDarwin then
                "${config.local.applications.onePassword.path}/Contents/MacOS/op-ssh-sign"
              else
                "/opt/1Password/op-ssh-sign";
          };

          settings = {
            user = {
              name = user.fullName;
              inherit (user) email;
            };

            init = {
              defaultBranch = "main";
              # Mandatory under feature.experimental = true, which otherwise selects reftable.
              defaultRefFormat = "files";
            };

            feature = {
              experimental = true;
              manyFiles = true;
            };

            lfs.ssh.automultiplex = false;
            pull.rebase = false;

            push = {
              default = "current";
              autoSetupRemote = true;
              followTags = true;
            };

            diff = {
              algorithm = "histogram";
              colorMoved = "default";
              submodule = "log";
            }
            // lib.mapAttrs (_: row: {
              textconv = row.command;
              cachetextconv = true;
            }) textconv;

            merge = {
              conflictstyle = "zdiff3";
              ff = false;
            };

            fetch = {
              prune = true;
              prunetags = true;
              writeCommitGraph = true;
              parallel = 0;
              followRemoteHEAD = "always";
            };

            submodule.fetchJobs = 0;
            branch.sort = "-committerdate";

            rebase = {
              autoSquash = true;
              autoStash = true;
              updateRefs = true;
            };

            status.branch = true;
            log.date = "iso";
            column.ui = "auto";
            tag.sort = "version:refname";
            commit.verbose = true;

            rerere = {
              enabled = true;
              autoUpdate = true;
            };
          }
          // lib.optionalAttrs isDarwin {
            credential.helper = "osxkeychain";
          };
        };

        # --- [DELTA] --------------------------------------------------------------------
        delta = {
          enable = true;
          enableGitIntegration = true;

          options = {
            navigate = true;
            side-by-side = "hunk,140";

            line-numbers = true;
            line-numbers-minus-style = git.deleted.color;
            line-numbers-plus-style = git.added.color;
            line-numbers-zero-style = "dim";
            line-numbers-left-format = "{nm:>4}⋮";
            line-numbers-right-format = "{np:>4}│";

            file-style = "bold";
            file-decoration-style = "none";
            file-added-label = git.added.ascii;
            file-copied-label = git.renamed.ascii;
            file-modified-label = git.modified.ascii;
            file-removed-label = git.deleted.ascii;
            file-renamed-label = git.renamed.ascii;

            hunk-header-style = "file line-number";
            hunk-header-decoration-style = "box";

            commit-decoration-style = "bold box ul";

            blame-palette = projections.blameRamp;
            blame-separator-style = "dim";
            blame-timestamp-output-format = "%Y-%m-%d %H:%M";

            minus-style = "syntax ${roles.diff.del.hex}";
            minus-emph-style = "syntax bold ${roles.diff.delEmph.hex}";
            plus-style = "syntax ${roles.diff.add.hex}";
            plus-emph-style = "syntax bold ${roles.diff.addEmph.hex}";

            grep-output-type = "ripgrep";
            grep-match-word-style = "bold ${roles.accent.secondary.hex}";
            grep-file-style = "bold ${roles.state.info.hex}";

            word-diff-regex = "\\w+|[^[:space:]]";
            relative-paths = true;

            syntax-theme = theme.name;
            true-color = "always";
            zero-style = "dim syntax";

            hyperlinks = true;
            hyperlinks-file-link-format =
              if host.hasGui then "vscode://file/{path}:{line}" else "file://{host}{path}";
          };
        };

        # --- [ALIASES] ------------------------------------------------------------------
        zsh = {
          shellAliases = {
            g = "git";
            gcm = "git commit -m";
          }
          // lib.mapAttrs (_: cmd: "git forgit ${cmd}") forgit;

          siteFunctions = {
            gwt = ''
              (( $# )) && { git forgit worktree "$@"; return }
              local tree
              tree=$(git forgit worktree) || return
              [[ -d $tree ]] || return 0
              builtin cd -- "$tree"
            '';
            gwa = ''
              local tree
              tree=$(git forgit worktree_add "$@") || return
              [[ -d $tree ]] || return 0
              builtin cd -- "$tree"
            '';
          };
        };
      };

      # --- [FORGIT_ENV] -----------------------------------------------------------------
      home = {
        packages = [ pkgs.zsh-forgit ];
        sessionVariables = {
          FORGIT_FZF_DEFAULT_OPTS = ''
            --height=80%
            --preview-window=right:60%:border-bold
          '';
        }
        // forgitFzfOpts;
      };
    };
}
