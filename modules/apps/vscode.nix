{ config, inputs, ... }:
let
  inherit (config.local.manifest) pins;
  name = "Visual Studio Code - Insiders";
  nameShort = "Code - Insiders";
  userDataDirectory = "Library/Application Support/${nameShort}";
in
{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.vscode = {
    id = "com.microsoft.VSCodeInsiders";
    path = "/Applications/${name}.app";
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
      inherit (config.local) theme typography;
      inherit (config.local.applications.vscode.bins) code-insiders;

      # --- [PATHS] ----------------------------------------------------------------------

      dataFolderName = ".vscode-insiders";
      extensionsDir = "${config.home.homeDirectory}/${dataFolderName}/extensions";
      extensionsFile = "${extensionsDir}/extensions.json";
      userDataDir = "${config.home.homeDirectory}/${userDataDirectory}";
      devDir = baseNameOf config.local.host.devRoot;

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

      # --- [EXTENSIONS] -----------------------------------------------------------------

      # Dependencies install with their dependents, as the .NET runtime does with C#
      extensionSpec = {
        release = [
          "astral-sh.ty"
          "charliermarsh.ruff"
          "ctcuff.font-preview"
          "eugenebokhan.metal-analyzer"
          "evondev.dracula-high-contrast"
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
      pklExtension = {
        id = "pkl.pkl-vscode";
        inherit (pins.pkl-vscode) version;
        path = pkgs.fetchurl { inherit (pins.pkl-vscode) url hash; };
      };
      pklReceipt = "${config.xdg.stateHome}/vscode/pkl-vscode.json";

      # --- [PREFERENCES] ----------------------------------------------------------------

      json = pkgs.formats.json { };
      tools = {
        dotnet = osConfig.local.dotnet.root;
        # Gson writes the language server's final option fields during initialization.
        java = pkgs.runCommandLocal "pkl-lsp-java" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
          makeBinaryWrapper ${lib.getExe' pkgs.temurin-jre-bin-27 "java"} "$out" \
            --add-flag --enable-final-field-mutation=ALL-UNNAMED
        '';
        nixd = lib.getExe pkgs.nixd;
        nixfmt = lib.getExe pkgs.nixfmt;
        nixpkgs = inputs.nixpkgs.outPath;
        pkl = lib.getExe (pkgFor "pkl");
      };
      toolPaths = lib.mapAttrs (name: _: "${config.xdg.dataHome}/vscode/tools/${name}") tools;
      machineSettings = {
        "nix.serverPath" = toolPaths.nixd;
        "nix.serverSettings".nixd = {
          formatting.command = [ toolPaths.nixfmt ];
          nixpkgs.expr = "import ${builtins.toJSON toolPaths.nixpkgs} { }";
        };
        "dotnetAcquisitionExtension.sharedExistingDotnetPath" = "${toolPaths.dotnet}/dotnet";
        "pkl.cli.path" = toolPaths.pkl;
        "pkl.lsp.java.path" = toolPaths.java;
      };
      argvDefaults = json.generate "vscode-argv-defaults.json" {
        "enable-crash-reporter" = false;
        "remote-debugging-port" = "9223";
      };
      settings = {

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
        "settingsSync.ignoredSettings" = builtins.attrNames machineSettings;
        "telemetry.telemetryLevel" = "off";

        # --- [UPDATES]

        "update.restartWhenIdle" = true;

        # --- [TOML]

        # Use the formatter from the same extension that supplies TOML diagnostics.
        "[toml]"."editor.defaultFormatter" = "tombi-toml.tombi";

        # --- [NIX]

        "nix.enableLanguageServer" = true;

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

        # --- [CMAKE]

        # Machine scope, so VS Code ignores it in workspace settings
        "cmake.languageServerOnlyMode" = true;
      };
      settingsDefaults = json.generate "vscode-user-defaults.json" (machineSettings // settings);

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
          packageName = "vscode";
          inherit name nameShort dataFolderName;
        })
      ];

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ codeWait ];

      # --- [VSCODE] ---------------------------------------------------------------------

      programs.vscode-insiders = {
        enable = true;
        package = null;
        profiles.default.mutableUserSettings = true;
      };
      home.sessionVariables = {
        EDITOR = lib.getExe codeWait;
        VISUAL = lib.getExe codeWait;
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.dataFile = lib.mapAttrs' (
        name: source: lib.nameValuePair "vscode/tools/${name}" { inherit source; }
      ) tools;

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Keep user edits and deletions after initial creation, even when defaults change.
      local.activationStamps.seedVSCodePreferences.key = "vscode-initial-preferences";
      local.activationStamps.installVSCodeExtensions = { };
      home.activation = {
        seedVSCodePreferences = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          seedVSCodePreference() (
            local target=$1 staging
            [[ ! -e $target && ! -L $target ]] || return 0
            [[ ! -v DRY_RUN ]] || { printf 'seed %s\n' "$target"; return 0; }
            mkdir -p -- "''${target%/*}"
            staging=''${ mktemp -- "$target.XXXXXX"; }
            trap 'rm -f -- "$staging"' EXIT
            cat -- "$2" >"$staging"
            ln -T -- "$staging" "$target" || [[ -e $target || -L $target ]]
          )
          ${lib.concatMapAttrsStringSep "\n"
            (
              target: source:
              "seedVSCodePreference ${
                lib.escapeShellArgs [
                  target
                  source
                ]
              }"
            )
            {
              "${userDataDir}/User/settings.json" = settingsDefaults;
              "${config.home.homeDirectory}/${dataFolderName}/argv.json" = argvDefaults;
            }
          }
          unset -f seedVSCodePreference
        '';
        vscode-insidersProfiles = lib.mkIf (
          removeAttrs config.programs.vscode-insiders.profiles [ "default" ] == { }
        ) (lib.mkForce (lib.hm.dag.entryAfter [ "writeBoundary" ] ""));
        installVSCodeExtensions = lib.hm.dag.entryAfter [ "seedVSCodePreferences" ] ''
          provisionVSCodeExtensions() (
            local cli=${lib.escapeShellArg code-insiders}
            local index=${lib.escapeShellArg extensionsFile}
            local receipt=${lib.escapeShellArg pklReceipt}
            local stamp=${lib.escapeShellArg "${config.xdg.stateHome}/activation/installVSCodeExtensions.stamp"}
            local -a code=(env -u VSCODE_IPC_HOOK_CLI -u VSCODE_PORTABLE "$cli"
              --user-data-dir ${lib.escapeShellArg userDataDir}
              --extensions-dir ${lib.escapeShellArg extensionsDir})
            local -a selector=(${lib.getExe pkgs.jq} -n
              --argjson desired ${lib.escapeShellArg (builtins.toJSON extensionSpec)}
              --argjson pin ${lib.escapeShellArg (builtins.toJSON pklExtension)})
            local -a args=()
            local bootstrap=false prior=/dev/null staging
            [[ ! -v DRY_RUN ]] || return 0
            [[ -x $cli ]] || return
            # The previous successful bootstrap also covers deliberate uninstalls.
            [[ -e $stamp ]] || bootstrap=true
            [[ ! -e $receipt ]] || prior=$receipt
            [[ -e $index || -L $index ]] || index=${pkgs.writeText "empty-extension-index.json" "[]"}
            mapfile -d "" -t args < <(
              "''${selector[@]}" --raw-output0 --argjson bootstrap "$bootstrap" --slurpfile prior "$prior" \
                --argjson captureReceipt false -f ${./vscode-extensions.jq} "$index"
            )
            wait "$!" || return
            local pin=''${args[0]} releaseCount=''${args[1]}
            if [[ -n $pin ]]; then
              run "''${code[@]}" --install-extension "$pin" || return
              mkdir -p -- "''${receipt%/*}" || return
              staging=''${ mktemp -- "$receipt.XXXXXX"; } || return
              trap 'rm -f -- "$staging"' EXIT
              "''${selector[@]}" -ec --argjson captureReceipt true -f ${./vscode-extensions.jq} \
                ${lib.escapeShellArg extensionsFile} >"$staging" || return
              mv -T -- "$staging" "$receipt" || return
            fi
            # The CLI requests prereleases for the entire Marketplace batch.
            (( releaseCount == 0 )) || run "''${code[@]}" "''${args[@]:2:releaseCount}" || return
            (( ''${#args[@]} == releaseCount + 2 )) || run "''${code[@]}" --pre-release "''${args[@]:releaseCount+2}"
          )
          provisionVSCodeExtensions || _stamp_write=0
          unset -f provisionVSCodeExtensions
        '';
      };
    };
}
