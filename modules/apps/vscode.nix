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
    spotlightExclude = [ userDataDirectory ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme;
      code-insiders = config.local.applications.vscode.bins.code-insiders.path;

      # --- [PATHS]

      extensionsDir = "${config.home.homeDirectory}/${dataFolderName}/extensions";
      extensionsFile = "${extensionsDir}/extensions.json";
      userDataDir = "${config.home.homeDirectory}/${userDataDirectory}";
      settingsFile = "${userDataDir}/User/settings.json";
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

      remoteExtensions = [
        "ast-grep.ast-grep-vscode"
        "oxc.oxc-vscode"
        "typescriptteam.native-preview"
      ];
      extensionSpec = {
        release = remoteExtensions ++ [
          "astral-sh.ty"
          "charliermarsh.ruff"
          "ctcuff.font-preview"
          "dprint.dprint"
          "eugenebokhan.metal-analyzer"
          themeExtension.id
          "jnoortheen.nix-ide"
          "jq-syntax-highlighting.jq-syntax-highlighting"
          "justinwme.swiftlint-vsx"
          "llvm-vs-code-extensions.vscode-clangd"
          "mads-hartmann.bash-ide-vscode"
          "ms-vscode-remote.remote-ssh"
          "ms-vscode.hexeditor"
          "pkief.material-icon-theme"
          "stylelint.vscode-stylelint"
          "tombi-toml.tombi"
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
        dotnet = "${pkgs.local.dotnet-sdk}/share/dotnet";
        java = pkgs.runCommandLocal "pkl-lsp-java" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
          makeBinaryWrapper ${lib.getExe pkgs.local.jre} "$out" \
            --add-flag --enable-final-field-mutation=ALL-UNNAMED
        '';
        nixd = lib.getExe pkgs.nixd;
        nixfmt = lib.getExe pkgs.nixfmt;
        nixpkgs = inputs.nixpkgs.outPath;
        pkl = lib.getExe (pkgFor "pkl");
        "pkl-lsp.jar" = pkgs.fetchurl { inherit (pins.pkl-lsp) url hash; };
        "psscriptanalyzer.psd1" = (mkLintFiles pkgs).psscriptanalyzer;
        pwsh = lib.getExe (pkgFor "powershell");
        tombi = lib.getExe (pkgFor "tombi");
      };
      toolPaths = lib.mapAttrs (name: _: "${config.xdg.dataHome}/vscode/tools/${name}") tools;
      machineSettings = {
        "oxc.path.node" = "${config.home.profileDirectory}/bin/node";
        "remote.SSH.defaultExtensions" = remoteExtensions;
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
        "dotnet.server.environmentVariables" = {
          DOTNET_STARTUP_HOOKS = "${pkgs.local.dotnet-sdk.buildHostPipeRemoval}";
          DOTNET_EnableDiagnostics_Debugger = "0";
          DOTNET_EnableDiagnostics_IPC = "0";
        };
        "pkl.cli.path" = toolPaths.pkl;
        "pkl.lsp.java.path" = toolPaths.java;
        "pkl.lsp.path" = toolPaths."pkl-lsp.jar";
        "powershell.powerShellAdditionalExePaths".pwsh = toolPaths.pwsh;
        "powershell.powerShellDefaultVersion" = "pwsh";
        "powershell.scriptAnalysis.settingsPath" = toolPaths."psscriptanalyzer.psd1";
        "tombi.env".TOMBI_CACHE_HOME = "${config.xdg.cacheHome}/tombi";
        "tombi.path" = toolPaths.tombi;
        "metal-analyzer.diagnostics.onType" = false;
        "metal-analyzer.indexing.enable" = false;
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

        "bashIde.backgroundAnalysisMaxFiles" = 0;

        # --- [TYPESCRIPT]

        "js/ts.experimental.useTsgo" = true;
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

        "cmake.languageServerOnlyMode" = true;
      };
    in
    {

      # --- [DEFINITIONS]

      local.applications.vscode.bins.code-wait = {
        path = code-insiders;
        flags = [ "--wait" ];
      };

      # --- [SESSION_VARIABLES]

      home.sessionVariables = lib.genAttrs [ "EDITOR" "VISUAL" ] (
        _: "${config.home.profileDirectory}/bin/code-wait"
      );

      # --- [CONFIG_FILES]

      xdg.dataFile = lib.mapAttrs' (
        name: source: lib.nameValuePair "vscode/tools/${name}" { inherit source; }
      ) tools;

      # --- [ACTIVATION]

      local.initialFiles.seedVSCodePreferences = {
        target = settingsFile;
        source = (pkgs.formats.json { }).generate "vscode-user-defaults.json" (machineSettings // settings);
      };
      home.activation.syncVSCodeMachineSettings = lib.hm.dag.entryAfter [ "seedVSCodePreferences" ] (
        lib.hm.generators.mkImpureConfigMerger {
          inherit pkgs;
          format = "json";
          empty = "{}";
          path = settingsFile;
          staticSettings = (pkgs.formats.json { }).generate "vscode-machine-settings.json" machineSettings;
          jqOperation = ''$dynamic * $static | ."settingsSync.ignoredSettings" |= (. + ($static | keys) | unique)'';
        }
      );
      local.activationStamps.installVSCodeExtensions.key = builtins.toJSON {
        inherit extensionSpec pklExtension;
      };
      home.activation.installVSCodeExtensions = lib.hm.dag.entryAfter [ "syncVSCodeMachineSettings" ] ''
        cli=${lib.escapeShellArg code-insiders}
        index=${lib.escapeShellArg extensionsFile}
        stamp=${lib.escapeShellArg "${config.local.activationStampDir}/installVSCodeExtensions.stamp"}
        seen_file=${lib.escapeShellArg "${config.xdg.stateHome}/vscode/desired-extensions.json"}
        code=(env -u VSCODE_IPC_HOOK_CLI -u VSCODE_PORTABLE "$cli"
          --user-data-dir ${lib.escapeShellArg userDataDir} --extensions-dir ${lib.escapeShellArg extensionsDir})
        [[ ! -v DRY_RUN ]] || exit 0
        [[ -x $cli ]] || exit
        bootstrap=false
        seen='[]'
        if [[ ! -e $stamp ]]; then
          bootstrap=true
        elif [[ -r $seen_file ]]; then
          seen=$(<"$seen_file")
        fi
        [[ -e $index ]] || index=/dev/null
        mapfile -d "" -t ext_plan < <(
          ${lib.getExe pkgs.jq} --raw-output0 -s --argjson bootstrap "$bootstrap" \
            --argjson seen "$seen" \
            --argjson desired ${lib.escapeShellArg (builtins.toJSON extensionSpec)} \
            --argjson pin ${lib.escapeShellArg (builtins.toJSON pklExtension)} '
              (add // []) | INDEX(.[]; .identifier.id | ascii_downcase) as $installed
              | ($seen | map(ascii_downcase) | INDEX(.[]; .)) as $seen_idx
              | (($installed[$pin.id] | .metadata.source == "vsix" and .version != $pin.version) // $bootstrap
                 | select(.) | $pin.path) // "",
                ($desired.release, $desired.preRelease
                 | map(
                     ascii_downcase as $id
                     | select(($bootstrap or ($seen_idx[$id] == null)) and ($installed[$id] == null))
                     | "--install-extension", .
                   )
                 | join("\n"))
            ' "$index"
        )
        wait "$!" || exit
        pin=''${ext_plan[0]-}
        release=()
        pre=()
        [[ -z ''${ext_plan[1]-} ]] || mapfile -t release <<<"''${ext_plan[1]}"
        [[ -z ''${ext_plan[2]-} ]] || mapfile -t pre <<<"''${ext_plan[2]}"
        [[ -z $pin ]] || run "''${code[@]}" --install-extension "$pin" || exit
        (( ! ''${#release[@]} )) || run "''${code[@]}" "''${release[@]}" || exit
        (( ! ''${#pre[@]} )) || run "''${code[@]}" --pre-release "''${pre[@]}" || exit
        mkdir -p -- "''${seen_file%/*}"
        printf '%s\n' ${
          lib.escapeShellArg (builtins.toJSON (extensionSpec.release ++ extensionSpec.preRelease))
        } >"$seen_file"
      '';
    };
}
