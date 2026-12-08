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
      inherit (config.local) host theme typography;
      inherit (config.local.applications.vscode.bins) code-insiders;

      # --- [PATHS] ----------------------------------------------------------------------

      dataFolderName = ".vscode-insiders";
      extensionsFile = "${config.home.homeDirectory}/${dataFolderName}/extensions/extensions.json";
      miseInstalls = "${config.xdg.dataHome}/mise/installs";

      # --- [APPEARANCE] -----------------------------------------------------------------

      colorTheme = "Evondev Dracula Darker Contrast";
      fontFamily = lib.concatStringsSep ", " (
        map (family: "'${family}'") typography.chains.mono ++ [ "monospace" ]
      );

      # --- [EXCLUSIONS] -----------------------------------------------------------------

      # Build outputs and links into the store, which file watchers and bash-ide indexing would otherwise walk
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
          "adobe.extendscript-debug"
          "alefragnani.project-manager"
          "astral-sh.ty"
          "charliermarsh.ruff"
          "ctcuff.font-preview"
          "editorconfig.editorconfig"
          "evondev.dracula-high-contrast"
          "hverlin.mise-vscode"
          "jnoortheen.nix-ide"
          "jq-syntax-highlighting.jq-syntax-highlighting"
          "llvm-vs-code-extensions.vscode-clangd"
          "mads-hartmann.bash-ide-vscode"
          "ms-vscode.hexeditor"
          "oxc.oxc-vscode"
          "pkief.material-icon-theme"
          "ricardofrantz.pdf-preview-next"
          "stylelint.vscode-stylelint"
          "sumneko.lua"
          "tombi-toml.tombi"
          "typescriptteam.native-preview"
          "xyqjay.vscode-xcconfig"
        ];
        preRelease = [
          "ms-dotnettools.csharp"
          "ms-vscode.cmake-tools"
          "redhat.java"
          "redhat.vscode-yaml"
          "rust-lang.rust-analyzer"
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
            "workbench.colorCustomizations"."[${colorTheme}]"."editorWarning.foreground" =
              theme.roles.state.warning.hex;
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
            "editor.dirtyDiff.useDiffPackage" = true;
            "editor.experimental.preferTreeSitter.css" = true;
            "editor.experimental.preferTreeSitter.ini" = true;
            "editor.experimental.preferTreeSitter.regex" = true;
            "editor.experimental.preferTreeSitter.typescript" = true;
            "editor.experimentalGpuAcceleration" = "editorView";
            "editor.minimalEdits.useDiffPackage" = true;
            "editor.renderWhitespace" = "trailing";
            "editor.textMateWebAssembly" = true;
            "diffEditor.hideUnchangedRegions.enabled" = true;
            "scm.structuralDiff.enabled" = true;
            "terminal.integrated.enablePersistentSessions" = false;
            "workbench.editorAssociations" = {
              "{hexdiff}:/**/*.*" = "hexEditor.hexedit";
              "*.{ttf,ttc,otf,woff,woff2}" = "font.detail.preview";
            };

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
            "search.followSymlinks" = false;
            # bash-ide follows symlinks and ignores watcher exclusions, and its list replaces the default one
            "bashIde.backgroundAnalysisIgnore" = [ "**/.git/**" ] ++ transientTrees;
            "projectManager.git.baseFolders" = [ host.devRoot ];

            # --- [PRIVACY]

            "chat.disableAIFeatures" = true;
            "extensions.ignoreRecommendations" = true;
            "json.schemaDownload.trustedDomains"."*" = true;
            "redhat.telemetry.enabled" = false;
            "security.workspace.trust.enabled" = false;
            "telemetry.telemetryLevel" = "off";

            # --- [FORMATTERS]

            "[c][cpp]"."editor.defaultFormatter" = "llvm-vs-code-extensions.vscode-clangd";
            "[csharp]"."editor.defaultFormatter" = "ms-dotnettools.csharp";
            "[javascript][javascriptreact][typescript][typescriptreact][json][jsonc][yaml]"."editor.defaultFormatter" =
              "oxc.oxc-vscode";
            "[lua]"."editor.defaultFormatter" = "sumneko.lua";
            "[nix]"."editor.defaultFormatter" = "jnoortheen.nix-ide";
            "[python]"."editor.defaultFormatter" = "charliermarsh.ruff";
            "[rust]"."editor.defaultFormatter" = "rust-lang.rust-analyzer";
            "[toml]"."editor.defaultFormatter" = "tombi-toml.tombi";

            # --- [NIX]

            "nix.enableLanguageServer" = true;
            "nix.serverPath" = lib.getExe pkgs.nixd;
            "nix.serverSettings".nixd = {
              formatting.command = [ (lib.getExe pkgs.nixfmt) ];
              nixpkgs.expr = "import ${inputs.nixpkgs} { }";
            };

            # --- [PYTHON]

            "ruff.showSyntaxErrors" = false;
            "ty.diagnosticMode" = "workspace";

            # --- [TYPESCRIPT]

            "js/ts.experimental.useTsgo" = true;

            # --- [RUST]

            "rust-analyzer.checkOnSave" = false;
            "rust-analyzer.hover.actions.debug.enable" = false;
            "rust-analyzer.hover.actions.run.enable" = false;
            "rust-analyzer.lens.debug.enable" = false;
            "rust-analyzer.lens.run.enable" = false;

            # --- [DOTNET]

            "csharp.inlayHints.enableInlayHintsForImplicitObjectCreation" = true;
            "csharp.inlayHints.enableInlayHintsForImplicitVariableTypes" = true;
            "csharp.inlayHints.enableInlayHintsForLambdaParameterTypes" = true;
            "csharp.inlayHints.enableInlayHintsForTypes" = true;
            "dotnet.backgroundAnalysis.analyzerDiagnosticsScope" = "fullSolution";
            "dotnet.backgroundAnalysis.compilerDiagnosticsScope" = "fullSolution";
            "dotnet.codeLens.enableTestsCodeLens" = false;
            "dotnet.enableXamlTools" = false;
            "dotnet.formatting.organizeImportsOnFormat" = true;
            "dotnet.inlayHints.enableInlayHintsForIndexerParameters" = true;
            "dotnet.inlayHints.enableInlayHintsForLiteralParameters" = true;
            "dotnet.inlayHints.enableInlayHintsForObjectCreationParameters" = true;
            "dotnet.inlayHints.enableInlayHintsForOtherParameters" = true;
            "dotnet.inlayHints.enableInlayHintsForParameters" = true;
            "dotnetAcquisitionExtension.enableLanguageModelTools" = false;

            # --- [CMAKE]

            "cmake.languageServerOnlyMode" = true;

            # --- [JAVA]

            "java.configuration.detectJdksAtStart" = false;
            "java.jdt.ls.lombokSupport.enabled" = false;
            "java.server.launchMode" = "Standard";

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
