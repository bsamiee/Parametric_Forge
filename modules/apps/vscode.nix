{ config, inputs, ... }:
let
  inherit (config.local.manifest) pins;
in
{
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
      extensionsFile = "${config.home.homeDirectory}/${dataFolderName}/extensions/extensions.json";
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
        ".cache"
        ".direnv"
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

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications.vscode = {
        id = "com.microsoft.VSCodeInsiders";
        path = "/Applications/Visual Studio Code - Insiders.app";
        bins.code-insiders = "${config.local.applications.vscode.path}/Contents/Resources/app/bin/code";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ codeWait ];

      # --- [VSCODE] ---------------------------------------------------------------------

      programs.vscode-insiders = {
        enable = true;
        package = null;
        argvSettings = {
          "enable-crash-reporter" = false;
          "remote-debugging-port" = "9223";
        };
        profiles.default = {
          mutableUserSettings = true;
          userSettings = {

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
            "search.experimental.useIgnoreFilesInFindFiles" = true;
            "search.followSymlinks" = false;
            # Scoped to projects, so a Markdown prompt a terminal opens through EDITOR stays editable text, as do diffs
            "workbench.diffEditorAssociations"."**/Developer/**/*.md" = "default";
            "workbench.editorAssociations"."**/Developer/**/*.md" = "vscode.markdown.preview.editor";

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
      };
      home.sessionVariables = {
        EDITOR = lib.getExe codeWait;
        VISUAL = lib.getExe codeWait;
      };

      # --- [EXTENSIONS] -----------------------------------------------------------------

      # Reads the extension index in place of starting the CLI, so a run with nothing missing costs no Electron launch
      home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        code=${lib.escapeShellArg code-insiders}
        if [[ -x $code ]]; then
          declare -A installed=()
          if [[ -f ${lib.escapeShellArg extensionsFile} ]]; then
            while IFS=$'\t' read -r id version preRelease; do
              installed[$id]="$version $preRelease"
            done < <(jq -r '.[] | [(.identifier.id | ascii_downcase), .version, (.metadata.preRelease // false)] | @tsv' ${lib.escapeShellArg extensionsFile})
          fi
          release=() preRelease=()
          for id in ${lib.escapeShellArgs marketplace.release}; do
            [[ -v installed[$id] ]] || release+=(--install-extension "$id")
          done
          for id in ${lib.escapeShellArgs marketplace.preRelease}; do
            [[ ''${installed[$id]-} == *" true" ]] || preRelease+=(--install-extension "$id")
          done
          (( ''${#release[@]} == 0 )) || run "$code" "''${release[@]}"
          (( ''${#preRelease[@]} == 0 )) || run "$code" "''${preRelease[@]}" --pre-release --force
          ${lib.concatMapAttrsStringSep "\n" (
            id: pin:
            ''[[ ''${installed[${lib.escapeShellArg id}]-} == "${pin.version} "* ]] || run "$code" --install-extension ${
              pkgs.fetchurl { inherit (pin) url hash; }
            } --force''
          ) vsix}
        fi
      '';
    };
}
