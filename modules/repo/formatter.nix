{ config, lib, ... }:
let

  # --- [LINT] ---------------------------------------------------------------------------

  # Each shell entry links the locked baseline at `.cache/lint`; Python versions and product rules stay in each project
  lineLength = 200;
  lint = {
    ruff = {
      line-length = lineLength;
      preview = true;
      format = {
        exclude = [ "*.md" ];
        docstring-code-format = true;
        skip-magic-trailing-comma = true;
      };
      lint = {
        select = [ "ALL" ];
        ignore = [
          # `skip-magic-trailing-comma` removes the commas COM812 adds
          "missing-trailing-comma"
          # Counts push one-caller helper extraction
          "complex-structure"
          "too-many-branches"
          "too-many-locals"
          "too-many-parameters"
          "too-many-positional-parameters"
          "too-many-public-methods"
          "too-many-return-statements"
          "too-many-statements"
          "too-many-statements-in-try-clause"
          # Extraction into a local or class only one site reads
          "f-string-in-exception"
          "lambda-assignment"
          "magic-value-comparison"
          "raise-exception-with-message"
          # Operator getters return untyped results where a lambda keeps its type
          "reimplemented-operator"
          "string-literal-in-exception"
          # Fixes mark always-loaded modules lazy
          "typing-only-first-party-import"
          "typing-only-standard-library-import"
          "typing-only-third-party-import"
          # Commands resolve tools on the shell's PATH through argument vectors
          "start-process-with-no-shell"
          "start-process-with-partial-path"
          "subprocess-without-shell-equals-true"
          "suspicious-subprocess-import"
          # Nominal receiver types do not prove exact builtin mutation
          "check-and-remove-from-set"
          "for-loop-set-mutations"
          "repeated-append"
          # Type checkers own these
          "any-type"
          "undefined-name"
          # Constructed lengths, set membership, exact identity values, combinator closures, license headers, and symlink-free `..` folding
          "batched-without-explicit-strict"
          "zip-without-explicit-strict"
          "compare-with-tuple"
          "float-equality-comparison"
          "function-uses-loop-variable"
          "missing-copyright-notice"
          "os-path-abspath"
          # Standalone scripts hold no package; package projects select it again
          "implicit-namespace-package"
        ];
        per-file-ignores = {
          "/**/tests/**" = [ "assert" ];
          "/**/debug_endpoint.py" = [ "debugger" ];
        };
        flake8-bandit.check-typed-exception = true;
        flake8-import-conventions = {
          extend-aliases = {
            "dask.array" = "da";
            "dask.dataframe" = "dd";
            datetime = "datetime";
            scipy = "sp";
            sympy = "sym";
            xarray = "xr";
          };
          banned-from = [ "builtins" ];
        };
        flake8-tidy-imports = {
          ban-lazy = [
            "abc"
            "os"
            "sys"
          ];
          ban-relative-imports = "all";
        };
        isort = {
          combine-as-imports = true;
          force-sort-within-sections = true;
          order-by-type = false;
          split-on-trailing-comma = false;
        };
        pycodestyle.max-line-length = 300;
        pydoclint.ignore-one-line-docstrings = true;
        pydocstyle.convention = "google";
        # Protocol properties type module attributes, which ty matches to a property alone
        pylint.allow-dunder-method-names = [
          "__name__"
          "__version__"
        ];
        # `# --- [LABEL]` dividers open with a task tag, so commented-out-code skips them
        task-tags = [
          "---"
          "TODO"
          "FIXME"
          "XXX"
        ];
      };
    };
    ty = {
      environment.python-platform = "all";
      project-manager.script = "uv";
      analysis = {
        return-type-inference = "always";
        strict-equality-semantics = true;
        strict-generic-narrowing = true;
      };
      rules.all = "error";
    };
    # Every default rule runs; Invoke-Formatter applies the formatting rules listed here
    psscriptanalyzer.Rules =
      lib.genAttrs
        [
          "PSAlignAssignmentStatement"
          "PSAvoidExclaimOperator"
          "PSAvoidSemicolonsAsLineTerminators"
          "PSAvoidUsingDoubleQuotesForConstantString"
          "PSPlaceOpenBrace"
          "PSUseConsistentParameterSetName"
          "PSUseConsistentParametersKind"
          "PSUseCorrectCasing"
          "PSUseSingleValueFromPipelineParameter"
        ]
        (_: {
          Enable = true;
        })
      // {
        PSAvoidLongLines = {
          Enable = true;
          MaximumLineLength = lineLength;
        };
        PSAvoidTrailingWhitespace = { };
        PSAvoidUsingCmdletAliases = { };
        PSPlaceCloseBrace = {
          Enable = true;
          NewLineAfter = false;
        };
        # Comment-based help blocks break the one-line comment rule
        PSProvideCommentHelp.Enable = false;
        PSUseCompatibleSyntax = {
          Enable = true;
          TargetVersions = [ "7.0" ];
        };
        # Analyzer default restated, as the VS Code formatter reads it against another default
        PSUseConsistentIndentation = {
          Enable = true;
          PipelineIndentation = "IncreaseIndentationForFirstPipeline";
        };
        PSUseConsistentWhitespace = {
          Enable = true;
          CheckParameter = true;
          CheckPipeForRedundantWhitespace = true;
          IgnoreAssignmentOperatorInsideHashTable = true;
        };
      };
  };
  # PowerShell data-file literal, the one settings form PSScriptAnalyzer reads
  toPsd1 =
    value:
    {
      set = "@{${lib.concatMapAttrsStringSep ";" (key: v: " ${key} = ${toPsd1 v}") value} }";
      list = "@(${lib.concatMapStringsSep ", " toPsd1 value})";
      bool = "$" + lib.boolToString value;
      int = toString value;
      string = "'${lib.replaceStrings [ "'" ] [ "''" ] value}'";
    }
    .${builtins.typeOf value};
  mkLintFiles =
    pkgs:
    let
      formats.psscriptanalyzer = {
        extension = "psd1";
        generate = name: value: pkgs.writeText name (toPsd1 value);
      };
      toml = {
        extension = "toml";
        inherit (pkgs.formats.toml { }) generate;
      };
    in
    lib.mapAttrs (
      tool: settings:
      let
        format = formats.${tool} or toml;
      in
      format.generate "${tool}.${format.extension}" settings
    ) lint;
  mkLintHome =
    pkgs:
    mkLintFiles pkgs
    |> lib.mapAttrs' (tool: file: lib.nameValuePair ".config/${tool}/${file.name}" file)
    |> pkgs.linkFarm "lint-home";

  # --- [TREEFMT] ------------------------------------------------------------------------

  # Formatter module of every project without hk.pkl
  treefmt =
    {
      config,
      options,
      pkgs,
      ...
    }:
    let
      # Ruff resolves its baseline fallback from this home
      ruff =
        pkgs.runCommandLocal "ruff-lint-baseline"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "ruff";
          }
          "makeBinaryWrapper ${lib.getExe pkgs.local.ruff} $out/bin/ruff --unset XDG_CONFIG_HOME --set HOME ${mkLintHome pkgs}";
    in
    {
      options.enablePowerShell = lib.mkEnableOption "PowerShell formatting and PSScriptAnalyzer linting (pulls CoreCLR)";
      config = {
        projectRootFile = "flake.nix";
        # PowerShell loads the system ICU tables when PSScriptAnalyzer starts.
        build.check = lib.mkIf (config.enablePowerShell && pkgs.stdenv.hostPlatform.isDarwin) (
          source:
          (options.build.check.default source).overrideAttrs {
            sandboxProfile = ''(allow file-read* (subpath "/usr/share/icu"))'';
          }
        );
        programs = {
          deadnix = {
            enable = true;
            priority = -15;
          };
          # Each subject writes its attributes as dotted paths, so repeated top-level keys are the layout
          statix = {
            enable = true;
            disabled-lints = [ "repeated_keys" ];
            priority = -10;
          };
          nixf-diagnose = {
            enable = true;
            priority = -5;
          };
          nixfmt.enable = true;
          # Notebook code cells are Python that ruff lints and formats in place
          ruff-check = {
            enable = true;
            package = ruff;
            priority = -5;
            includes = [
              "*.py"
              "*.pyi"
              "*.ipynb"
            ];
          };
          ruff-format = {
            enable = true;
            package = ruff;
            includes = [
              "*.py"
              "*.pyi"
              "*.ipynb"
            ];
          };
          tombi = {
            enable = true;
            package = pkgs.local.tombi;
          };
          stylua.enable = true;
          rustfmt.enable = true;
          oxfmt = {
            enable = true;
            package = pkgs.local.oxfmt;
          };
        };
        settings = {
          excludes = [
            ".editorconfig"
            "pnpm-lock.yaml"
          ]
          ++ map (name: "**/${name}") [
            ".editorconfig"
            ".gitattributes"
            ".gitignore"
            ".gitmodules"
            # Templates a build fills in
            "*.rb.in"
            "LICENSE"
            "go.mod"
            "go.sum"
            "package-lock.json"
            "pnpm-lock.yaml"
          ];
          # Scripts print their results, and no module imports a documented API from them
          formatter.ruff-check.options = [
            "--no-cache"
            "--extend-ignore=D1,T201"
          ];
          formatter.ruff-format.options = [ "--no-cache" ];
          # Invoke-Formatter rewrites changed files alone, then any analyzer finding fails the run
          formatter.psscriptanalyzer = lib.mkIf config.enablePowerShell {
            command = lib.getExe pkgs.bash;
            # treefmt starts formatters with stdin closed, under which CoreCLR fails to start
            options = [
              "-c"
              ''exec ${
                lib.getExe (pkgs.local.powershell.withModules (m: [ m.PSScriptAnalyzer ]))
              } -NoLogo -NoProfile -NonInteractive -CommandWithArgs "$0" "$@" </dev/null''
              ''
                $settings = '${(mkLintFiles pkgs).psscriptanalyzer}'
                $args.ForEach({ @{ Path = $_; Source = Get-Content -LiteralPath $_ -Raw } }).ForEach({
                    $_ + @{ Text = Invoke-Formatter -ScriptDefinition $_.Source -Settings $settings }
                }).Where({ $_.Text -cne $_.Source }).ForEach({ Set-Content -LiteralPath $_.Path -Value $_.Text -NoNewline })
                $args | ForEach-Object { Invoke-ScriptAnalyzer -Path $_ -Settings $settings } | Tee-Object -Variable found |
                    ForEach-Object { '{0}:{1}:{2}: {3} [{4}]' -f $_.ScriptPath, $_.Line, $_.Column, $_.Message, $_.RuleName }
                exit [int] [bool] $found
              ''
            ];
            includes = [
              "*.ps1"
              "*.psd1"
              "*.psm1"
            ];
          };
        };
      };
    };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.lib = {
    inherit
      lint
      mkLintFiles
      mkLintHome
      treefmt
      ;
  };

  perSystem =
    { pkgs, ... }:
    {
      treefmt = {
        enablePowerShell = true;
        settings = {
          on-unmatched = "fatal";
          excludes = [
            "*.jq"
            "*.md"
            ".github/actions/nix-env/versions.json"
            "modules/macos/Casks/*.rb"
          ];
          formatter.jactionlint = {
            command = lib.getExe' pkgs.coreutils "env";
            options = [
              "PATH=${lib.makeBinPath [ pkgs.shellcheck ]}"
              (lib.getExe pkgs.jactionlint)
              "--config-file"
              "${pkgs.writeText "jactionlint.yaml" (
                builtins.toJSON {
                  profile = "pedantic";
                  rules = {
                    self-hosted-runner = {
                      allow = [
                        "ubuntu-*"
                        "xcode-*"
                      ];
                      pull-request-only = true;
                    };
                    timeout-too-long.max = 120;
                    # Pedantic checks name create-pull-request, whose signed API commits as the App gh lacks
                    superfluous-actions.pedantic = false;
                    # Every CI job reads and publishes the private cache
                    secrets-outside-env.allow = lib.filter (lib.hasPrefix "NIX_CACHE_") (
                      lib.attrNames config.local.secrets.refs
                    );
                  };
                  # Hosted labels the workflows name beside the CI plan's runners
                  self-hosted-runner = {
                    labels = lib.uniqueStrings (
                      [ "ubuntu-slim" ] ++ lib.catAttrs "runner" (lib.attrValues config.flake.lib.ciPlan.runners)
                    );
                    strict-labels = true;
                  };
                  shellcheck.reenable = [
                    "SC2043"
                    "SC2050"
                    "SC2157"
                    "SC2194"
                  ];
                }
              )}"
              "--fix"
              "--no-online"
              "--strict-exit"
            ];
            includes = [
              ".github/workflows/*.yml"
              ".github/actions/*/action.yml"
            ];
          };
        };
      };
    };
}
