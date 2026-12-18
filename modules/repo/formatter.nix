{ lib, ... }:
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
    { pkgs, ... }:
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
      flakeCheck = lib.mkDefault false;
      programs = {
        nixfmt.enable = true;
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
        oxfmt.enable = true;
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
        formatter.ruff-format.options = [ "--no-cache" ];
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

  perSystem.treefmt.settings.excludes = [
    "*.md"
    ".github/actions/nix-env/versions.json"
  ];
}
