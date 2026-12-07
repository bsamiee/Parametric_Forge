{
  config,
  host,
  lib,
  pkgs,
  ...
}:
let
  inherit (config.local) applications theme;
  inherit (theme) roles projections;
  git = projections.gitHex;
  identity = {
    name = "Bardia Samiee";
    email = "b.samiee93@gmail.com";
    publicKey =
      host.ssh.publicKey
      |> lib.splitString " "
      |> lib.take 2
      |> lib.concatStringsSep " ";
  };
  trustedPrincipals = [ identity.email ];
  idmlText = pkgs.writeShellApplication {
    name = "idml-text";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.unzip
      pkgs.local.yq-go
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
  textconv = {
    pdf = {
      glob = "*.pdf";
      command = "${lib.getExe' pkgs.local.mupdf "mutool"} draw -F txt -o -";
    };
    exif = {
      glob = "*.psd";
      command = lib.getExe pkgs.local.exiftool;
    };
    idml = {
      glob = "*.idml";
      command = lib.getExe idmlText;
    };
  };
in
{
  programs.git = {
    enable = true;

    ignores = [
      ".DS_Store"
      ".claude/agent-memory-local/"
      ".claude/settings.local.json"
      ".claude/worktrees/"
    ];
    attributes = lib.mapAttrsToList (driver: row: "${row.glob} diff=${driver}") textconv;

    includes = [
      {
        condition = "gitdir:${host.user.home}/Developer/*/.git/modules/";
        contents.core.fsmonitor = true;
      }
    ];

    signing = {
      key = "key::${identity.publicKey}";
      format = "ssh";
      signByDefault = true;
      signer = "${applications.onePassword.path}/Contents/MacOS/op-ssh-sign";
      allowedSigners = lib.concatMapStrings (
        principal: "${principal} namespaces=\"git\" ${identity.publicKey}\n"
      ) trustedPrincipals;
    };

    settings = {
      user = { inherit (identity) name email; };
      init = {
        defaultBranch = "main";
        defaultRefFormat = "files";
      };
      feature.experimental = true;
      core.untrackedCache = true;
      credential.helper = "osxkeychain";
      index.skipHash = true;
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
        updateRefs = true;
      };

      status.branch = true;

      log.date = "iso";

      column.ui = "auto";
      tag.sort = "version:refname";

      commit.verbose = true;
      rerere.enabled = true;
    };
  };

  programs.delta = {
    enable = true;
    enableGitIntegration = true;

    options = {
      navigate = true;
      side-by-side = true;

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
      grep-match-word-style = "bold magenta";
      grep-file-style = "blue bold";

      word-diff-regex = "\\w+|[^[:space:]]";
      relative-paths = true;

      syntax-theme = theme.name;
      true-color = "always";
      zero-style = "dim syntax";

      hyperlinks = true;
      hyperlinks-file-link-format = "vscode://file/{path}:{line}";
    };
  };
}
