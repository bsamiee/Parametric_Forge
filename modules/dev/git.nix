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

      idmlText = pkgs.writeTextFile {
        name = "idml-text";
        destination = "/bin/idml-text";
        executable = true;
        text = ''
          #!${lib.getExe (pythonFor pkgs)}
          from argparse import ArgumentParser
          from subprocess import run
          from zipfile import ZipFile

          parser = ArgumentParser(description="Report an IDML package as text for Git diff.")
          parser.add_argument("package")
          with ZipFile(parser.parse_args().package) as package:
              for member in sorted(package.infolist(), key=lambda info: info.filename):
                  print(f"== {member.filename}", flush=True)
                  if member.filename.endswith(".xml"):
                      run(("${lib.getExe' pkgs.libxml2 "xmllint"}", "--format", "-"),
                          input=package.read(member), check=True)
        '';
      };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.zsh-forgit ];

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Git reads this after the Home Manager XDG file and writes global edits here.
      local.initialFiles.git = lib.mkIf config.programs.git.enable {
        target = "${config.home.homeDirectory}/.gitconfig";
        source = pkgs.writeText "gitconfig" "";
      };

      # --- [GIT] ------------------------------------------------------------------------

      programs.git =
        let
          # Recursive worktree includes launch monitors inside dependency caches.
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
              command = lib.getExe' idmlText "idml-text";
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
            ++ lib.pipe (user.repositories or { }) [
              (lib.filterAttrs (_: repo: (repo.gitEmail or null) != null))
              (lib.mapAttrsToList (
                name: repo: {
                  condition = "gitdir:${host.devRoot}/${name}/";
                  contents.user.email = repo.gitEmail;
                }
              ))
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
              # Mandatory under feature.experimental = true, which otherwise selects reftable
              defaultRefFormat = "files";
            };

            feature = {
              experimental = true;
              manyFiles = true;
            };

            commitGraph.changedPaths = true;
            transfer.fsckObjects = true;
            fsck.zeroPaddedFilemode = "ignore";

            # Git 2.56.1 reverses the documented default reflog expiration periods
            gc = {
              reflogExpire = "90.days";
              reflogExpireUnreachable = "30.days";
            };
            # Auto maintenance after writes repacks geometrically in place of gc, with no scheduler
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
              renames = "copies"; # Activates existing delta.file-copied-label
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
          dark = true;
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
          hyperlinks-file-link-format =
            if isDarwin then
              "${lib.head config.local.applications.vscode.schemes}://file/{path}:{line}"
            else
              "file://{host}{path}";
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
