{ lib, ... }:
let

  # --- [LINT] ---------------------------------------------------------------------------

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
          "missing-trailing-comma"
          "complex-structure"
          "too-many-branches"
          "too-many-locals"
          "too-many-parameters"
          "too-many-positional-parameters"
          "too-many-public-methods"
          "too-many-return-statements"
          "too-many-statements"
          "too-many-statements-in-try-clause"
          "f-string-in-exception"
          "lambda-assignment"
          "magic-value-comparison"
          "raise-exception-with-message"
          "reimplemented-operator"
          "string-literal-in-exception"
          "typing-only-first-party-import"
          "typing-only-standard-library-import"
          "typing-only-third-party-import"
          "start-process-with-no-shell"
          "start-process-with-partial-path"
          "subprocess-without-shell-equals-true"
          "suspicious-subprocess-import"
          "check-and-remove-from-set"
          "for-loop-set-mutations"
          "repeated-append"
          "any-type"
          "undefined-name"
          "batched-without-explicit-strict"
          "zip-without-explicit-strict"
          "compare-with-tuple"
          "float-equality-comparison"
          "function-uses-loop-variable"
          "missing-copyright-notice"
          "os-path-abspath"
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
        pylint.allow-dunder-method-names = [
          "__name__"
          "__version__"
        ];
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
        PSProvideCommentHelp.Enable = false;
        PSUseCompatibleSyntax = {
          Enable = true;
          TargetVersions = [ "7.0" ];
        };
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

  treefmt =
    { pkgs, ... }:
    let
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

  perSystem =
    { config, pkgs, ... }:
    {

      # --- [OPTIONS]

      options.local.generatedFiles = lib.mkOption {
        type = lib.types.attrsOf lib.types.package;
        default = { };
      };

      # --- [TREEFMT]

      config.treefmt.settings = {
        excludes = [ "*.md" ];
        formatter = lib.mapAttrs' (
          file: source:
          lib.nameValuePair "generate${lib.replaceStrings [ "/" "." ] [ "-" "_" ] file}" {
            command = lib.getExe' pkgs.coreutils "cp";
            options = [ "${source}" ];
            includes = [ file ];
            priority = -1;
          }
        ) config.local.generatedFiles;
      };
    };
}
