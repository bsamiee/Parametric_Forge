{
  flake.modules.homeManager.core =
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
      trustedPrincipals = lib.unique [
        user.email
        user.personalEmail
        user.workEmail
      ];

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
    in
    {
      programs = {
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

        gh = {
          enable = true;
          settings = {
            git_protocol = "ssh";
            pager = "cat";
            telemetry = "disabled";
            prompt = "disabled";
            spinner = "disabled";
          };
        };
      };

      home.packages = [
        pkgs.actionlint
        pkgs.jactionlint
        pkgs.zizmor
      ];
    };
}
