{ config, inputs, ... }:
let
  inherit (config.local.manifest) pins;
  inherit (config.flake.lib) mkLintFiles;
  psRules = config.flake.lib.lint.psscriptanalyzer.Rules;
  name = "Visual Studio Code - Insiders";
  nameShort = "Code - Insiders";
  dataFolderName = ".vscode-insiders";
  userDataDirectory = "Library/Application Support/${nameShort}";
in
{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.vscode = {
    id = "com.microsoft.VSCodeInsiders";
    path = "/Applications/${name}.app";
    # Catalog appBins put the bundle's own code-insiders on PATH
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
    defaults.NSAppSleepDisabled = true;
    spotlightExclude = [ userDataDirectory ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      osConfig,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (config.local.applications.vscode.bins) code-insiders;

      # --- [PATHS]

      extensionsDir = "${config.home.homeDirectory}/${dataFolderName}/extensions";
      extensionsFile = "${extensionsDir}/extensions.json";
      userDataDir = "${config.home.homeDirectory}/${userDataDirectory}";
      devDir = baseNameOf config.local.host.devRoot;

      # --- [APPEARANCE]

      themeExtension =
        {
          dracula = {
            id = "evondev.dracula-high-contrast";
            name = "Evondev Dracula Darker Contrast New Color";
          };
        }
        .${theme.name};
      fontFamily = lib.concatStringsSep ", " (
        map (family: "'${family}'") theme.fonts.chains.mono ++ [ "monospace" ]
      );

      # --- [EXCLUSIONS]

      # Build outputs and links into the store, which file watchers would otherwise walk
      transientTrees = map (tree: "**/${tree}/**") [
        ".artifacts"
        ".build"
        ".cache"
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

      # --- [EXTENSIONS]

      # Dependencies install with their dependents, as the .NET runtime does with C#
      extensionSpec = {
        release = [
          "astral-sh.ty"
          "charliermarsh.ruff"
          "ctcuff.font-preview"
          "eugenebokhan.metal-analyzer"
          themeExtension.id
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
          "ms-vscode.powershell"
          "redhat.vscode-yaml"
        ];
      };
      pklExtension = {
        id = "pkl.pkl-vscode";
        inherit (pins.pkl-vscode) version;
        path = pkgs.fetchurl { inherit (pins.pkl-vscode) url hash; };
      };

      # --- [PREFERENCES]

      tools = {
        dotnet = osConfig.local.dotnet.root;
        # Gson writes final option fields of the language server during initialization
        java = pkgs.runCommandLocal "pkl-lsp-java" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
          makeBinaryWrapper ${lib.getExe pkgs.local.jre} "$out" \
            --add-flag --enable-final-field-mutation=ALL-UNNAMED
        '';
        nixd = lib.getExe pkgs.nixd;
        nixfmt = lib.getExe pkgs.nixfmt;
        nixpkgs = inputs.nixpkgs.outPath;
        pkl = lib.getExe (pkgFor "pkl");
        "psscriptanalyzer.psd1" = (mkLintFiles pkgs).psscriptanalyzer;
        pwsh = lib.getExe (pkgFor "powershell");
        tombi = lib.getExe pkgs.local.tombi;
      };
      toolPaths = lib.mapAttrs (name: _: "${config.xdg.dataHome}/vscode/tools/${name}") tools;
      machineSettings = {
        # Errors only, nixd otherwise streams every LSP message to the output channel
        "nix.serverPath" = [
          toolPaths.nixd
          "--log=error"
          "--semantic-tokens=true"
        ];
        "nix.serverSettings".nixd = {
          formatting.command = [ toolPaths.nixfmt ];
          nixpkgs.expr = "import ${builtins.toJSON toolPaths.nixpkgs} { }";
        };
        "dotnetAcquisitionExtension.sharedExistingDotnetPath" = "${toolPaths.dotnet}/dotnet";
        "pkl.cli.path" = toolPaths.pkl;
        "pkl.lsp.java.path" = toolPaths.java;
        # Extension finds Homebrew installs alone
        "powershell.powerShellAdditionalExePaths".pwsh = toolPaths.pwsh;
        "powershell.powerShellDefaultVersion" = "pwsh";
        "powershell.scriptAnalysis.settingsPath" = toolPaths."psscriptanalyzer.psd1";
        # Patched server in place of the one bundled with the extension
        "tombi.path" = toolPaths.tombi;
      };
      settings = {

        # --- [APPEARANCE]

        "workbench.colorTheme" = themeExtension.name;
        "workbench.colorCustomizations"."[${themeExtension.name}]" = {
          "editorError.background" = "${theme.roles.state.danger.hex}33";
          "editorOverviewRuler.errorForeground" = theme.roles.state.danger.hex;
          "editorOverviewRuler.warningForeground" = theme.roles.state.warning.hex;
          "editorWarning.background" = "${theme.roles.state.warning.hex}26";
          "editorWarning.foreground" = theme.roles.state.warning.hex;
        };
        "workbench.iconTheme" = "material-icon-theme";
        "editor.fontFamily" = fontFamily;
        "debug.console.fontFamily" = fontFamily;

        # --- [EDITOR]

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
        "settingsSync.ignoredSettings" = builtins.attrNames machineSettings;
        "telemetry.telemetryLevel" = "off";

        # --- [UPDATES]

        "update.restartWhenIdle" = true;

        # --- [TOML]

        "[toml]"."editor.defaultFormatter" = "tombi-toml.tombi";

        # --- [NIX]

        "nix.enableLanguageServer" = true;

        # --- [POWERSHELL]

        # Extension formatter reads its own keys, so each whose default differs follows the analyzer baseline
        "powershell.codeFormatting.autoCorrectAliases" = psRules ? PSAvoidUsingCmdletAliases;
        "powershell.codeFormatting.avoidSemicolonsAsLineTerminators" =
          psRules.PSAvoidSemicolonsAsLineTerminators.Enable;
        "powershell.codeFormatting.newLineAfterCloseBrace" = psRules.PSPlaceCloseBrace.NewLineAfter;
        "powershell.codeFormatting.pipelineIndentationStyle" =
          psRules.PSUseConsistentIndentation.PipelineIndentation;
        "powershell.codeFormatting.trimWhitespaceAroundPipe" =
          psRules.PSUseConsistentWhitespace.CheckPipeForRedundantWhitespace;
        "powershell.codeFormatting.useConstantStrings" =
          psRules.PSAvoidUsingDoubleQuotesForConstantString.Enable;
        "powershell.codeFormatting.useCorrectCasing" = psRules.PSUseCorrectCasing.Enable;
        "powershell.codeFormatting.whitespaceBetweenParameters" =
          psRules.PSUseConsistentWhitespace.CheckParameter;
        "powershell.promptToUpdatePowerShell" = false;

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

        # --- [CMAKE]

        # Machine scope, so VS Code ignores it in workspace settings
        "cmake.languageServerOnlyMode" = true;
      };

      # --- [CODE_WAIT]

      codeWait = pkgs.writeShellScriptBin "code-wait" ''exec ${lib.escapeShellArg code-insiders} --wait "$@"'';
    in
    {

      # --- [PACKAGES]

      home.packages = [ codeWait ];
      home.sessionVariables = {
        EDITOR = lib.getExe codeWait;
        VISUAL = lib.getExe codeWait;
      };

      # --- [CONFIG_FILES]

      xdg.dataFile = lib.mapAttrs' (
        name: source: lib.nameValuePair "vscode/tools/${name}" { inherit source; }
      ) tools;

      # --- [ACTIVATION]

      # User edits and deletions persist after the first seed, even when defaults change
      local.initialFiles.seedVSCodePreferences = {
        target = "${userDataDir}/User/settings.json";
        source = (pkgs.formats.json { }).generate "vscode-user-defaults.json" (machineSettings // settings);
      };
      # Desired set installs once per machine so later uninstalls stay, and the Pkl VSIX follows its pin
      local.activationStamps.installVSCodeExtensions = { };
      home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter [ "seedVSCodePreferences" ] ''
        provisionVSCodeExtensions() (
          local cli=${lib.escapeShellArg code-insiders} index=${lib.escapeShellArg extensionsFile}
          local bootstrap=false pin
          local -a release pre code=(env -u VSCODE_IPC_HOOK_CLI -u VSCODE_PORTABLE "$cli"
            --user-data-dir ${lib.escapeShellArg userDataDir} --extensions-dir ${lib.escapeShellArg extensionsDir})
          [[ ! -v DRY_RUN ]] || return 0
          [[ -x $cli ]] || return
          [[ -e ${lib.escapeShellArg "${config.xdg.stateHome}/activation/installVSCodeExtensions.stamp"} ]] || bootstrap=true
          [[ -e $index ]] || index=/dev/null
          {
            IFS= read -r pin
            read -ra release
            read -ra pre
          } < <(
            ${lib.getExe pkgs.jq} -rs --argjson bootstrap "$bootstrap" \
              --argjson desired ${lib.escapeShellArg (builtins.toJSON extensionSpec)} \
              --argjson pin ${lib.escapeShellArg (builtins.toJSON pklExtension)} '
                (add // []) | INDEX(.[]; .identifier.id | ascii_downcase) as $installed
                | (($installed[$pin.id] | .metadata.source == "vsix" and .version != $pin.version) // $bootstrap
                   | select(.) | $pin.path) // "",
                  ($desired.release, $desired.preRelease
                   | map(select($bootstrap and $installed[ascii_downcase] == null) | "--install-extension", .) | join(" "))
              ' "$index"
          )
          wait "$!" || return
          [[ -z $pin ]] || run "''${code[@]}" --install-extension "$pin" || return
          # CLI requests prereleases for the entire Marketplace batch
          (( ! ''${#release[@]} )) || run "''${code[@]}" "''${release[@]}" || return
          (( ! ''${#pre[@]} )) || run "''${code[@]}" --pre-release "''${pre[@]}"
        )
        provisionVSCodeExtensions || _stamp_write=0
        unset -f provisionVSCodeExtensions
      '';
    };
}
