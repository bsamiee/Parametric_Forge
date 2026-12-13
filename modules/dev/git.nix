{ pythonFor, ... }:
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
      inherit (config.local) host theme user;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (theme) roles;
      inherit (roles) git;

      # --- [IDML_TEXT] ------------------------------------------------------------------

      idmlText =
        pkgs.runCommandLocal "idml-text"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "idml-text";
          }
          ''
            makeBinaryWrapper ${
              lib.getExe ((pythonFor pkgs).withPackages (p: [ p.defusedxml ]))
            } "$out/bin/idml-text" --add-flag ${./idml-text.py}
          '';
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.zsh-forgit ];

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Git reads this after the Home Manager XDG file and writes global edits here
      local.initialFiles.git = {
        target = "${config.home.homeDirectory}/.gitconfig";
        source = pkgs.writeText "gitconfig" "";
      };

      # --- [GIT] ------------------------------------------------------------------------

      programs.git =
        let
          # Recursive worktree includes launch monitors inside dependency caches
          monitored = lib.optionals isDarwin [
            "worktree:${host.devRoot}/*"
            "gitdir:${host.devRoot}/*/.git/modules/"
          ];
          textconv = lib.optionalAttrs isDarwin {
            pdf = {
              glob = "*.pdf";
              command = "${lib.getExe' (pkgFor "mupdf") "mutool"} draw -F txt -o -";
            };
            exif = {
              glob = "*.psd";
              command = "${lib.getExe pkgs.exiftool} -G1 -a -s -x System:all -x ExifTool:all";
            };
            idml = {
              glob = "*.idml";
              command = lib.getExe idmlText;
            };
          };
        in
        {
          enable = true;
          lfs.enable = true;
          ignores = [
            "*.swo"
            "*.swp"
            ".DS_Store"
            ".claude/agent-memory-local/"
            ".claude/settings.local.json"
            ".claude/worktrees/"
          ];

          attributes = lib.mapAttrsToList (driver: row: "${row.glob} diff=${driver}") textconv;

          includes =
            map (condition: {
              inherit condition;
              contents.core.fsmonitor = true;
            }) monitored
            # Projects with hk register their own hooks; the platform repository formats the staged paths through its flake, keeping treefmt's cache and leaving other unstaged files alone
            ++ [
              {
                condition = "gitdir:${host.devRoot}/${user.flakeRepository}/";
                contents.hook.fmt = {
                  event = "pre-commit";
                  command = "git diff --cached --name-only --diff-filter=d -z | xargs -0 -r nix fmt -- --fail-on-change --on-unmatched=debug";
                };
              }
            ];

          signing = {
            key = "key::${user.signingKey}";
            format = "ssh";
            allowedSigners = "${user.personalEmail},${user.workEmail} namespaces=\"git\" ${user.signingKey}\n";
          }
          // lib.optionalAttrs isDarwin {
            signByDefault = true;
            signer = "${config.local.applications.onePassword.path}/Contents/MacOS/op-ssh-sign";
          };

          settings = {
            user = {
              name = user.fullName;
              email = user.personalEmail;
            };

            init = {
              defaultBranch = "main";
              # Nix's libgit2 fetcher and starship's gitoxide read no reftable repositories
              defaultRefFormat = "files";
            };

            feature = {
              experimental = true;
              manyFiles = true;
            };

            commitGraph.changedPaths = true;
            transfer = {
              fsckObjects = true;
              bundleURI = true;
            };
            fsck.zeroPaddedFilemode = "ignore";

            # Git 2.56.1 swaps the documented reachable and unreachable reflog expiry defaults
            gc = {
              reflogExpire = "90.days";
              reflogExpireUnreachable = "30.days";
            };
            # Auto maintenance repacks after writes; scheduled prefetch over SSH remotes would prompt 1Password
            maintenance.strategy = "geometric";

            lfs = {
              ssh.automultiplex = false;
              setlockablereadonly = false;
            };
            pull.ff = true;

            push = {
              default = "current";
              autoSetupRemote = true;
              followTags = true;
            };

            diff = {
              algorithm = "histogram";
              colorMoved = "default";
              mnemonicPrefix = true;
              # Copy detection scans every modified file as a source: Rasm diff --stat 504 to 392 ms without it
              renames = true;
              submodule = "log";
            }
            // lib.mapAttrs (_: row: {
              textconv = row.command;
              cachetextconv = true;
            }) textconv;

            alias.dft = "-c pager.diff=true -c diff.external=${lib.getExe config.programs.difftastic.package} diff";

            merge.ff = false;

            fetch = {
              prune = true;
              writeCommitGraph = true;
              parallel = 0;
              followRemoteHEAD = "always";
              fsck.zeroPaddedFilemode = "ignore";
            };

            submodule.fetchJobs = 0;
            branch.sort = "-committerdate";

            rebase = {
              autoSquash = true;
              autoStash = true;
              updateRefs = true;
              missingCommitsCheck = "warn";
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

      # --- [DIFFTASTIC] -----------------------------------------------------------------

      programs.difftastic.enable = true;

      # --- [MERGIRAF] -------------------------------------------------------------------

      programs.mergiraf = {
        enable = true;
        enableGitIntegration = true;
      };

      # --- [DELTA] ----------------------------------------------------------------------

      programs.delta = {
        enable = true;
        package = pkgs.wrapped.delta;
        enableGitIntegration = true;

        options = {
          navigate = true;
          ${theme.polarity} = true;
          side-by-side = "hunk,140";
          difftastic-command = lib.getExe config.programs.difftastic.package;
          confirm-discard = "never";

          line-numbers = true;
          line-numbers-minus-style = git.deleted.color.hex;
          line-numbers-plus-style = git.added.color.hex;
          line-numbers-zero-style = "dim";
          line-numbers-left-format = "{nm:>4}⋮";
          line-numbers-right-format = "{np:>4}│";

          file-style = "bold diffstat";
          file-decoration-style = "none";
          file-added-label = git.added.ascii;
          file-copied-label = git.renamed.ascii;
          file-modified-label = git.modified.ascii;
          file-removed-label = git.deleted.ascii;
          file-renamed-label = git.renamed.ascii;

          hunk-header-style = "file line-number";
          hunk-header-decoration-style = "box";

          commit-decoration-style = "bold box ul";

          blame-palette = lib.concatMapStringsSep " " (role: roles.surface.${role}.hex) [
            "base"
            "raised"
            "overlay"
            "selected"
          ];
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
          hyperlinks-file-link-format = "file://{host}{path}";
        }
        // lib.optionalAttrs isDarwin {
          hyperlinks-file-link-format = "${lib.head config.local.applications.vscode.schemes}://file/{path}:{line}";
        };
      };

      # --- [FORGIT] ---------------------------------------------------------------------

      home.sessionVariables =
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
    };
}
