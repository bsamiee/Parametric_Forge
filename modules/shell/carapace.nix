{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  # Completion behavior stays inside the binary, so no CARAPACE_* variable reaches the session
  local.wrappers.carapace =
    { lib, pkgFor, ... }:
    {
      package = lib.mkDefault (pkgFor "carapace");
      envDefault = lib.genAttrs [ "CARAPACE_HIDDEN" "CARAPACE_LENIENT" "CARAPACE_MATCH" ] (_: "1");
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshInit,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
      inherit (config.local.carapace) excludes;

      # --- [ZSH_INIT_SCRIPT]

      # Init registers in bulk through _comps and reads the command name without a fork per Tab
      carapaceInit =
        zshInit "carapace-init"
          {
            CARAPACE_BUILTINS = "zsh";
            CARAPACE_ENV = "0";
            CARAPACE_EXCLUDES = lib.concatStringsSep "," excludes;
            XDG_CONFIG_HOME =
              config.xdg.configFile
              |> lib.filterAttrs (name: file: file.enable && lib.hasPrefix "carapace/" name)
              |> lib.mapAttrs (_: file: file.source)
              |> pkgs.linkFarm "carapace-config";
          }
          ''
            export XDG_CACHE_HOME=$TMPDIR
            ${lib.getExe config.programs.carapace.package} _carapace zsh > $out/init.zsh
            substituteInPlace $out/init.zsh \
              --replace-fail "export PATH=\"$XDG_CONFIG_HOME/carapace/bin:\$PATH\"" "" \
              --replace-fail '"$(basename $words[1])"' "\''${words[1]:t}" \
              --replace-fail 'compdef _carapace_completer ' '() { local -a c=(_carapace_completer); _comps+=(''${argv:^^c}) } '
          '';
    in
    {

      # --- [OPTIONS]

      # Native 0ms Zsh builtins, file/text completers, and tools shipping their own Zsh completers stay off carapace
      options.local.carapace.excludes = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "alias"
          "bat"
          "bg"
          "builtin"
          "cat"
          "cd"
          "cf"
          "chdir"
          "chmod"
          "chown"
          "cloudflare"
          "command"
          "cp"
          "cut"
          "diff"
          "dirs"
          "disown"
          "du"
          "echo"
          "eval"
          "exec"
          "exit"
          "export"
          "eza"
          "fg"
          "file"
          "find"
          "grep"
          "head"
          "jobs"
          "kill"
          "less"
          "ln"
          "ls"
          "mkdir"
          "mv"
          "open"
          "popd"
          "printf"
          "pushd"
          "pwd"
          "read"
          "rm"
          "rmdir"
          "sed"
          "set"
          "sort"
          "source"
          "stat"
          "tail"
          "tee"
          "touch"
          "tr"
          "type"
          "unalias"
          "uniq"
          "unset"
          "vim"
          "wc"
          "which"
        ];
        description = "Commands excluded from carapace so native Zsh completers handle them without spawning a subprocess.";
      };

      # --- [CARAPACE]

      config.programs.carapace = {
        enable = true;
        package = pkgs.wrapped.carapace;
      };

      # --- [CONFIG_FILES]

      config.xdg.configFile = {
        "carapace/styles.json".source = (pkgs.formats.json { }).generate "carapace-styles.json" {
          carapace =
            theme.hexOf {
              Value = roles.text.primary;
              Description = roles.text.muted;
              Usage = roles.text.subtle;
              FlagArg = roles.accent.primary;
              FlagMultiArg = roles.accent.secondary;
              FlagNoArg = roles.accent.structural;
              FlagOptArg = roles.state.warning;
              KeywordAmbiguous = roles.state.warning;
              KeywordNegative = roles.state.danger;
              KeywordPositive = roles.state.success;
              KeywordUnknown = roles.text.muted;
              LogLevelDebug = roles.text.muted;
              LogLevelError = roles.state.danger;
              LogLevelInfo = roles.state.info;
              LogLevelTrace = roles.text.subtle;
              LogLevelWarning = roles.state.warning;
              Highlight1 = roles.accent.primary;
              Highlight2 = roles.state.warning;
              Highlight3 = roles.accent.secondary;
              Highlight4 = roles.accent.structural;
              Highlight5 = roles.state.success;
            }
            // lib.mapAttrs (_: c: "bold ${c.hex}") {
              Error = roles.state.danger;
              LogLevelCritical = roles.state.danger;
              LogLevelFatal = roles.accent.secondary;
            };
        };
      }
      // (lib.genAttrs' [
        "doppler"
        "hostinger"
        "ipsw"
        "pdfcpu"
        "regctl"
        "tscli"
        "yq"
      ] (name: lib.nameValuePair "carapace/choices/${name}" { text = "${name}/cobra@bridge"; }));

      # --- [DEFERRED_INIT]

      config.local.zsh.deferred.carapace = lib.hm.dag.entryAfter [ "compinit" ] ''
        source ${carapaceInit}/init.zsh
      '';
    };
}
