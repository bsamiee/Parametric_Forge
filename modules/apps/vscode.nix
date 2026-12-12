{ config, inputs, ... }:
let
  inherit (config.local.manifest) pins;
in
{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.vscode = {
    id = "com.microsoft.VSCodeInsiders";
    path = "/Applications/Visual Studio Code - Insiders.app";
    # The application catalog puts the bundle's own code-insiders on PATH
    cask = {
      name = "visual-studio-code@insiders";
      args.no_binaries = true;
    };
    appBins.code-insiders = "Contents/Resources/app/bin/code";
    utis = [
      "public.json"
      "public.xml"
      "public.plain-text"
      "public.source-code"
    ];
    extensions = [
      "txt"
      "md"
      "mdx"
      "yaml"
      "yml"
      "nix"
      "lua"
      "py"
      "js"
      "jsx"
      "tsx"
      "idjs"
      "psjs"
      "typ"
      "rs"
      "sh"
      "zsh"
      "bash"
      "rb"
      "php"
      "pl"
      "c"
      "h"
      "cpp"
      "hpp"
      "m"
      "mm"
      "kt"
      "swift"
      "cs"
      "csproj"
      "css"
      "jsonc"
      "json5"
      "toml"
      "pkl"
      "kdl"
      "jq"
      "xcconfig"
      "conf"
      "bib"
      "env"
      "sql"
      "csv"
      "tsv"
      "log"
      "sln"
      "slnx"
      "props"
      "targets"
      "resolved"
    ];
    schemes = [ "vscode-insiders" ];
    preventSleep = true;
    spotlightExclude = [ "Library/Application Support/Code - Insiders" ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme typography;
      inherit (config.local.applications.vscode.bins) code-insiders;

      # --- [PATHS] ----------------------------------------------------------------------

      dataFolderName = ".vscode-insiders";
      extensionsDir = "${config.home.homeDirectory}/${dataFolderName}/extensions";
      extensionsFile = "${extensionsDir}/extensions.json";
      devDir = baseNameOf config.local.host.devRoot;
      miseInstalls = "${config.xdg.dataHome}/mise/installs";

      # --- [APPEARANCE] -----------------------------------------------------------------

      colorTheme = "Evondev Dracula Darker Contrast New Color";
      fontFamily = lib.concatStringsSep ", " (
        map (family: "'${family}'") typography.chains.mono ++ [ "monospace" ]
      );

      # --- [EXCLUSIONS] -----------------------------------------------------------------

      # Build outputs and links into the store, which file watchers would otherwise walk
      transientTrees = map (tree: "**/${tree}/**") [
        ".artifacts"
        ".build"
        ".cache"
        ".direnv"
        ".nx"
        ".ruff_cache"
        ".venv"
        "__pycache__"
        "node_modules"
        "result"
        "result-*"
        "target"
      ];
      lockfiles = map (file: "**/${file}") [
        "Cargo.lock"
        "bun.lock"
        "flake.lock"
        "packages.lock.json"
        "pnpm-lock.yaml"
        "uv.lock"
      ];

      # --- [MARKETPLACE] ----------------------------------------------------------------

      # Dependencies install with their dependents, as the .NET runtime does with C#
      marketplace = {
        release = [
          "astral-sh.ty"
          "charliermarsh.ruff"
          "ctcuff.font-preview"
          "eugenebokhan.metal-analyzer"
          "evondev.dracula-high-contrast"
          "hverlin.mise-vscode"
          "jnoortheen.nix-ide"
          "jq-syntax-highlighting.jq-syntax-highlighting"
          "justinwme.swiftlint-vsx"
          "llvm-vs-code-extensions.vscode-clangd"
          "mads-hartmann.bash-ide-vscode"
          "ms-vscode.hexeditor"
          "oxc.oxc-vscode"
          "pkief.material-icon-theme"
          "stylelint.vscode-stylelint"
          "tombi-toml.tombi"
          "typescriptteam.native-preview"
          "xyqjay.vscode-xcconfig"
        ];
        preRelease = [
          "ms-dotnettools.csharp"
          "ms-vscode.cmake-tools"
          "redhat.vscode-yaml"
        ];
      };

      # --- [VSIX] -----------------------------------------------------------------------

      vsix."pkl.pkl-vscode" = pins.pkl-vscode;

      # --- [CODE_WAIT] ------------------------------------------------------------------

      codeWait = pkgs.writeShellScriptBin "code-wait" ''exec ${lib.escapeShellArg code-insiders} --wait "$@"'';
    in
    {
      imports = [
        (import "${inputs.home-manager}/modules/programs/vscode/mkVscodeModule.nix" {
          modulePath = [
            "programs"
            "vscode-insiders"
          ];
          name = "Visual Studio Code - Insiders";
          packageName = "vscode";
          nameShort = "Code - Insiders";
          inherit dataFolderName;
        })
      ];

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ codeWait ];

      # --- [VSCODE] ---------------------------------------------------------------------

      programs.vscode-insiders = {
        enable = true;
        package = null;
        argvSettings = {
          "enable-crash-reporter" = false;
          "js-flags" = "--max-old-space-size=4096";
          "remote-debugging-port" = "9223";
        };
        profiles.default.userSettings = {

          # --- [APPEARANCE]

          "workbench.colorTheme" = colorTheme;
          "workbench.colorCustomizations"."[${colorTheme}]" = {
            "editorError.background" = "${theme.roles.state.danger.hex}33";
            "editorOverviewRuler.errorForeground" = theme.roles.state.danger.hex;
            "editorOverviewRuler.warningForeground" = theme.roles.state.warning.hex;
            "editorWarning.background" = "${theme.roles.state.warning.hex}26";
            "editorWarning.foreground" = theme.roles.state.warning.hex;
          };
          "workbench.iconTheme" = "material-icon-theme";
          "material-icon-theme.files.associations" = {
            "Cargo.toml" = "rust";
            "clippy.toml" = "rust";
            "rust-toolchain.toml" = "rust";
            "rustfmt.toml" = "rust";
            "Directory.Build.props" = "visualstudio";
            "Directory.Build.targets" = "visualstudio";
            "Directory.Packages.props" = "nuget";
          };
          "material-icon-theme.folders.associations".".artifacts" = "dist";
          "editor.fontFamily" = fontFamily;
          "terminal.integrated.fontFamily" = fontFamily;
          "debug.console.fontFamily" = fontFamily;

          # --- [EDITOR]

          "editor.accessibilitySupport" = "off";
          "editor.codeLens" = false;
          "editor.dirtyDiff.useDiffPackage" = true;
          "editor.experimental.preferTreeSitter.css" = true;
          "editor.experimental.preferTreeSitter.ini" = true;
          "editor.experimental.preferTreeSitter.regex" = true;
          "editor.experimental.preferTreeSitter.typescript" = true;
          "editor.glyphMargin" = false;
          "editor.lightbulb.enabled" = "off";
          "editor.minimalEdits.useDiffPackage" = true;
          # Labels the minimap with section dividers, underlining a top-level one
          "editor.minimap.markSectionHeaderRegex" =
            ''(?:--- |<!-- )\[(?<label>[A-Z0-9_]+)\](?<separator> [-─]+)?'';
          "editor.renderWhitespace" = "trailing";
          "editor.textMateWebAssembly" = true;
          "problems.showCurrentInStatus" = true;
          "terminal.integrated.enablePersistentSessions" = false;

          # --- [EXPLORER]

          "explorer.compactFolders" = false;
          "explorer.confirmDelete" = false;
          "explorer.confirmDragAndDrop" = false;
          "explorer.fileNesting.enabled" = true;
          "explorer.fileNesting.expand" = false;
          "explorer.fileNesting.patterns" = {
            ".gitignore" = ".gitattributes";
            "CLAUDE.md" = "AGENTS.md";
            "Cargo.toml" = "Cargo.lock, rust-toolchain.toml, rustfmt.toml, clippy.toml";
            "Directory.Build.props" =
              "Directory.Build.targets, Directory.Packages.props, global.json, NuGet.config";
            "README.md" = "LICENSE";
            "flake.nix" = "flake.lock";
            "package.json" = "bun.lock, pnpm-lock.yaml, pnpm-workspace.yaml";
            "pyproject.toml" = "uv.lock";
          };

          # --- [FILES]

          "files.readonlyFromPermissions" = true;
          "files.readonlyInclude" = lib.genAttrs lockfiles (_: true);
          "files.watcherExclude" = lib.genAttrs transientTrees (_: true);
          "search.exclude" = lib.genAttrs transientTrees (_: true);
          "search.experimental.useIgnoreFilesInFindFiles" = true;
          "search.followSymlinks" = false;
          # Scoped to projects, so a Markdown prompt a terminal opens through EDITOR stays editable text, as do diffs
          "workbench.diffEditorAssociations"."**/${devDir}/**/*.md" = "default";
          "workbench.editorAssociations"."**/${devDir}/**/*.md" = "vscode.markdown.preview.editor";

          # --- [GIT]

          "git.blame.statusBarItem.template" = "\${subject} (\${authorDateAgo})";

          # --- [PRIVACY]

          "chat.agentHost.ahpJsonlLoggingEnabled" = false;
          "chat.disableAIFeatures" = true;
          "extensions.ignoreRecommendations" = true;
          "json.schemaDownload.trustedDomains"."*" = true;
          "security.workspace.trust.enabled" = false;
          "telemetry.telemetryLevel" = "off";

          # --- [UPDATES]

          "update.restartWhenIdle" = true;

          # --- [TOML]

          # oxc-vscode also formats TOML, and tombi's string tokens would paint over the languages mise-vscode injects into strings
          "[toml]"."editor.defaultFormatter" = "tombi-toml.tombi";
          "tombi.semanticTokens.strings.enabled" = false;

          # --- [NIX]

          "nix.enableLanguageServer" = true;
          "nix.serverPath" = lib.getExe pkgs.nixd;
          "nix.serverSettings".nixd = {
            formatting.command = [ (lib.getExe pkgs.nixfmt) ];
            nixpkgs.expr = "import ${inputs.nixpkgs} { }";
          };

          # --- [PYTHON]

          "ruff.showSyntaxErrors" = false;

          # --- [SHELL]

          # Open files keep their analysis and shellcheck, and no workspace walk runs
          "bashIde.backgroundAnalysisMaxFiles" = 0;

          # --- [TYPESCRIPT]

          "js/ts.experimental.useTsgo" = true;
          # Its auto value on Insiders checks every file twice to log diagnostics that differ between runs
          "js/ts.server.trackFlakyDiagnostics" = "never";

          # --- [CPP]

          "clangd.arguments" = [
            "--pch-storage=disk"
            "--background-index=false"
            "-j=4"
          ];

          # --- [DOTNET]

          "csharp.inlayHints.enableInlayHintsForImplicitObjectCreation" = true;
          "csharp.inlayHints.enableInlayHintsForImplicitVariableTypes" = true;
          "csharp.inlayHints.enableInlayHintsForLambdaParameterTypes" = true;
          "csharp.inlayHints.enableInlayHintsForTypes" = true;
          "dotnet.codeLens.enableReferencesCodeLens" = false;
          "dotnet.codeLens.enableTestsCodeLens" = false;
          "dotnet.enableXamlTools" = false;
          "dotnet.inlayHints.enableInlayHintsForIndexerParameters" = true;
          "dotnet.inlayHints.enableInlayHintsForLiteralParameters" = true;
          "dotnet.inlayHints.enableInlayHintsForObjectCreationParameters" = true;
          "dotnet.inlayHints.enableInlayHintsForOtherParameters" = true;
          "dotnet.inlayHints.enableInlayHintsForParameters" = true;
          "dotnet.inlayHints.suppressInlayHintsForParametersThatDifferOnlyBySuffix" = true;
          "dotnet.inlayHints.suppressInlayHintsForParametersThatMatchArgumentName" = true;
          "dotnet.inlayHints.suppressInlayHintsForParametersThatMatchMethodIntent" = true;
          "dotnetAcquisitionExtension.enableLanguageModelTools" = false;
          # The system DOTNET_ROOT names the Nix SDK, so the language server would otherwise load projects with it
          "dotnetAcquisitionExtension.sharedExistingDotnetPath" =
            "${config.programs.mise.globalConfig.settings.dotnet.dotnet_root}/dotnet";

          # --- [CMAKE]

          # Machine scope, so VS Code ignores it in workspace settings
          "cmake.languageServerOnlyMode" = true;

          # --- [MISE]

          # Each focus or edit of a mise config runs mise outdated over the network
          "mise.showOutdatedToolGutterDecorations" = false;

          # --- [PKL]

          # Dock-launched VS Code sees no mise shims, so the Pkl CLI and its language server's JDK resolve through mise installs
          "pkl.cli.path" = "${miseInstalls}/pkl/latest/pkl";
          "pkl.lsp.java.path" = "${miseInstalls}/java/latest/bin/java";
        };
      };
      home.sessionVariables = {
        EDITOR = lib.getExe codeWait;
        VISUAL = lib.getExe codeWait;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps.installVSCodeExtensions.paths = map lib.escapeShellArg [
        extensionsFile
        extensionsDir
        code-insiders
      ];
      home.activation = {
        vscode-insidersProfiles = lib.mkIf (
          removeAttrs config.programs.vscode-insiders.profiles [ "default" ] == { }
        ) (lib.mkForce (lib.hm.dag.entryAfter [ "writeBoundary" ] ""));
        # Two-phase active-index reconciler reading .location.path from extensions.json after installs
        installVSCodeExtensions =
          let
            vsixSpec = lib.mapAttrs (_: pin: {
              inherit (pin) version;
              path = "${pkgs.fetchurl { inherit (pin) url hash; }}";
            }) vsix;
            pruneExtensions = true;
          in
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            code=${lib.escapeShellArg code-insiders}
            ext_json=${lib.escapeShellArg extensionsFile}
            if [[ ! -x $code ]]; then
              _stamp_write=0
            else
              idx_arg=(--argjson idx '[[]]')
              [[ ! -f $ext_json ]] || idx_arg=(--slurpfile idx "$ext_json")
              rel=() pre=() vsix=()
              if ! install_plan=''${ ${lib.getExe pkgs.jq} -rn "''${idx_arg[@]}" \
                --argjson rel ${lib.escapeShellArg (builtins.toJSON marketplace.release)} \
                --argjson pre ${lib.escapeShellArg (builtins.toJSON marketplace.preRelease)} \
                --argjson vsix ${lib.escapeShellArg (builtins.toJSON vsixSpec)} '
                (($idx[0] // []) | map({key: (.identifier.id | ascii_downcase), value: {v: .version, pre: (.metadata.preRelease // .metadata.isPreReleaseVersion // false)}}) | from_entries) as $inst
                | (
                    ($rel[] | select($inst[. | ascii_downcase] | not) | ["rel", .]),
                    ($pre[] | select(($inst[. | ascii_downcase].pre // false) | not) | ["pre", .]),
                    ($vsix | to_entries[] | select(($inst[.key | ascii_downcase].v // "") != .value.version) | ["vsix", .value.path])
                  ) | @tsv
              '; }; then
                printf 'vscode extensions: failed to plan installs\n' >&2
                _stamp_write=0
              else
                if [[ -n $install_plan ]]; then
                  while IFS=$'\t' read -r kind arg; do
                    case $kind in
                      rel) rel+=(--install-extension "$arg") ;;
                      pre) pre+=(--install-extension "$arg") ;;
                      vsix) vsix+=("$arg") ;;
                      *) ;;
                    esac
                  done <<<"$install_plan"
                fi
                (( ''${#rel[@]} == 0 )) || run "$code" "''${rel[@]}"
                (( ''${#pre[@]} == 0 )) || run "$code" "''${pre[@]}" --pre-release --force
                for arg in "''${vsix[@]}"; do run "$code" --install-extension "$arg" --force; done

                # Skip Phase 2 pruning during DRY_RUN if Phase 1 had pending installs
                if ${lib.boolToString pruneExtensions} && [[ -f $ext_json ]] && ! { [[ -v DRY_RUN ]] && (( ''${#rel[@]} + ''${#pre[@]} + ''${#vsix[@]} > 0 )); }; then
                  pkg_files=()
                  if active_paths=''${ ${lib.getExe pkgs.jq} -r '.[] | (.location.path // empty) + "/package.json"' "$ext_json"; }; then
                    while IFS= read -r p; do
                      [[ ! -f $p ]] || pkg_files+=("$p")
                    done <<<"$active_paths"
                    (( ''${#pkg_files[@]} )) || pkg_files=(/dev/null)
                    if rm_plan=''${ ${lib.getExe pkgs.jq} -rs --slurpfile idx "$ext_json" \
                      --argjson roots ${
                        lib.escapeShellArg (
                          builtins.toJSON (
                            map lib.toLower (marketplace.release ++ marketplace.preRelease ++ lib.attrNames vsix)
                          )
                        )
                      } '
                      (($idx[0] // []) | map(.identifier.id | ascii_downcase)) as $inst
                      | (map(select(type == "object" and has("publisher") and has("name")) | {key: ((.publisher + "." + .name) | ascii_downcase), value: ((.extensionDependencies // []) + (.extensionPack // []) | map(ascii_downcase))}) | from_entries) as $deps
                      | ({seen: [], next: $roots} | until((.next | length) == 0; .seen += .next | .seen as $s | .next = (([.next[] | $deps[.] // [] | .[]] | unique) - $s)) | .seen) as $keep
                      | $inst[] | select(. as $k | ($keep | index($k)) | not)
                    ' "''${pkg_files[@]}"; }; then
                      rm_ids=()
                      while IFS= read -r id; do [[ -z $id ]] || rm_ids+=(--uninstall-extension "$id"); done <<<"$rm_plan"
                      (( ''${#rm_ids[@]} == 0 )) || run "$code" "''${rm_ids[@]}"
                    else
                      printf 'vscode extensions: failed to plan pruning\n' >&2
                      _stamp_write=0
                    fi
                  else
                    printf 'vscode extensions: unreadable %s\n' "$ext_json" >&2
                    _stamp_write=0
                  fi
                fi
              fi
            fi
          '';
      };
    };
}
