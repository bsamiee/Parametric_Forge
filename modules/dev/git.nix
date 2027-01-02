{ sshAuthorizedKeys, ... }:
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme user;
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (theme) roles;
      inherit (roles) git;

      # --- [IDML_TEXT] ------------------------------------------------------------------

      idmlPython = pkgs.local.python.withPackages (p: [ p.defusedxml ]);
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.zsh-forgit ];

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.initialFiles.git = {
        target = "${config.home.homeDirectory}/.gitconfig";
        source = pkgs.writeText "gitconfig" "";
      };

      # --- [GIT] ------------------------------------------------------------------------

      programs.git =
        let
          textconv = lib.optionalAttrs isDarwin {
            pdf = {
              glob = "*.pdf";
              command = "${lib.getExe' pkgs.mupdf "mutool"} draw -F txt -o -";
            };
            exif = {
              glob = "*.psd";
              command = "${lib.getExe pkgs.exiftool} -G1 -a -s -x System:all -x ExifTool:all";
            };
            idml = {
              glob = "*.idml";
              command = "${lib.getExe idmlPython} ${./idml-text.py}";
            };
          };
        in
        {
          enable = true;
          lfs.enable = true;
          ignores = lib.splitString "\n" (lib.trim (lib.readFile ./gitignore));

          attributes = lib.mkAfter (
            lib.mapAttrsToList (driver: row: "${row.glob} diff=${driver}") textconv
            ++ map (lock: "${lock} merge=text") [
              "*.lock"
              "*-lock.*"
              "*.lock.json"
            ]
          );

          signing = {
            key = config.local.host.keys.identityFile;
            format = "ssh";
            signByDefault = true;
            allowedSigners = lib.concatMapStrings (
              key: "${user.personalEmail},${user.workEmail} namespaces=\"git\" ${key}\n"
            ) (sshAuthorizedKeys config.local);
          };

          includes = [ { path = ./gitconfig; } ];
          settings = {
            user = {
              name = user.fullName;
              email = user.personalEmail;
            };

            diff = lib.mapAttrs (_: row: {
              textconv = row.command;
              cachetextconv = true;
            }) textconv;

            alias.dft = "-c pager.diff=true -c diff.external=${lib.getExe config.programs.difftastic.package} diff";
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
        enableGitIntegration = !lib.elem "server" config.local.host.roles;
      };

      # --- [DELTA] ----------------------------------------------------------------------

      programs.delta = {
        enable = true;
        enableGitIntegration = true;

        options = {
          pager = config.programs.bat.config.pager;
          navigate = true;
          ${theme.polarity} = true;
          side-by-side = "hunk,140";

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
