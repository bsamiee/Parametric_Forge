{
  config,
  lib,
  self,
  ...
}:
let

  # --- [LINT] ---------------------------------------------------------------------------

  # Shell setup links the locked baseline to `.cache/lint`; Python versions and product rules stay in each project
  lint = {
    ruff = {
      line-length = 200;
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
          "string-literal-in-exception"
          # Fixes mark always-loaded modules lazy
          "typing-only-first-party-import"
          "typing-only-standard-library-import"
          "typing-only-third-party-import"
          # Commands resolve tools on the shell's PATH through argument vectors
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
  };
  mkLintHome =
    pkgs:
    lint
    |> lib.mapAttrsToList (
      tool: settings: {
        name = ".config/${tool}/${tool}.toml";
        path = (pkgs.formats.toml { }).generate "${tool}.toml" settings;
      }
    )
    |> pkgs.linkFarm "lint-home";

  # --- [TREEFMT] ------------------------------------------------------------------------

  treefmt =
    { pkgs, ... }:
    let
      # Ruff resolves its baseline fallback from this home
      ruff = args: {
        command = lib.getExe' pkgs.coreutils "env";
        options = [
          "-u"
          "XDG_CONFIG_HOME"
          "HOME=${mkLintHome pkgs}"
          (lib.getExe pkgs.local.ruff)
        ]
        ++ args
        ++ [ "--no-cache" ];
        includes = [
          "*.py"
          "*.pyi"
        ];
      };
    in
    {
      settings = {
        tree-root-file = "flake.nix";
        excludes = [
          "*.lock"
          "*.diff"
          "*.patch"
        ]
        ++
          lib.concatMap
            (name: [
              name
              "**/${name}"
            ])
            [
              ".editorconfig"
              ".gitattributes"
              ".gitignore"
              ".gitmodules"
              "LICENSE"
              "go.mod"
              "go.sum"
              "package-lock.json"
              "pnpm-lock.yaml"
            ];
        formatter = {
          deadnix = {
            command = lib.getExe pkgs.deadnix;
            options = [ "--edit" ];
            includes = [ "*.nix" ];
            priority = -15;
          };
          # Each subject writes its attributes as dotted paths, so repeated top-level keys are the layout
          statix = {
            command = lib.getExe pkgs.statix;
            options = [
              "fix"
              "--config"
              "${(pkgs.formats.toml { }).generate "statix.toml" { disabled = [ "repeated_keys" ]; }}"
            ];
            no-positional-arg-support = true;
            includes = [ "*.nix" ];
            priority = -10;
          };
          nixf-diagnose = {
            command = lib.getExe pkgs.nixf-diagnose;
            options = [ "--auto-fix" ];
            includes = [ "*.nix" ];
            priority = -5;
          };
          nixfmt = {
            command = lib.getExe pkgs.nixfmt;
            includes = [ "*.nix" ];
          };
          ruff-check =
            ruff [
              "check"
              "--fix-only"
            ]
            // {
              priority = -5;
            };
          ruff-format = ruff [ "format" ];
          tombi = {
            command = lib.getExe pkgs.local.tombi;
            options = [
              "format"
              "--offline"
            ];
            includes = [ "*.toml" ];
          };
          stylua = {
            command = lib.getExe pkgs.stylua;
            includes = [ "*.lua" ];
          };
          rustfmt = {
            command = lib.getExe' pkgs.rustfmt "rustfmt";
            options = [
              "--config"
              "skip_children=true"
              "--edition"
              "2024"
            ];
            includes = [ "*.rs" ];
          };
          oxfmt = {
            command = lib.getExe pkgs.local.oxfmt;
            includes = map (ext: "*.${ext}") [
              "cjs"
              "css"
              "graphql"
              "hbs"
              "html"
              "js"
              "json"
              "json5"
              "jsonc"
              "jsx"
              "md"
              "mdx"
              "mjs"
              "mustache"
              "scss"
              "ts"
              "tsx"
              "vue"
              "yaml"
              "yml"
            ];
          };
        };
      };
    };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.lib = { inherit lint mkLintHome treefmt; };

  perSystem =
    { pkgs, ... }:
    let
      # Hosted labels the workflows name beside the CI plan's runners
      jactionlint = builtins.toJSON {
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
          # Every CI job reads and publishes the private cache
          secrets-outside-env.allow = [
            "NIX_CACHE_R2_ACCESS_KEY"
            "NIX_CACHE_R2_SECRET_KEY"
            "NIX_CACHE_SIGNING_KEY"
          ];
        };
        self-hosted-runner = {
          labels = lib.uniqueStrings (
            [ "ubuntu-slim" ] ++ lib.catAttrs "runner" (lib.attrValues config.local.ci.runners)
          );
          strict-labels = true;
        };
        shellcheck.reenable = [
          "SC2043"
          "SC2050"
          "SC2157"
          "SC2194"
        ];
      };
      wrapper = pkgs.treefmt.withConfig [
        treefmt
        {
          runtimeInputs = [ pkgs.shellcheck ];
          settings.formatter.jactionlint = {
            command = lib.getExe pkgs.jactionlint;
            options = [
              "--config-file"
              "${pkgs.writeText "jactionlint.yaml" jactionlint}"
              "--fix"
              "--no-online"
              "--strict-exit"
            ];
            includes = [
              ".github/workflows/*.yml"
              ".github/actions/*/action.yml"
            ];
          };
          settings = {
            on-unmatched = "fatal";
            excludes = [
              "*.md"
              ".github/actions/nix-env/versions.json"
              "modules/macos/Casks/*.rb"
            ];
          };
        }
      ];
    in
    {
      formatter = wrapper;
      checks.treefmt = wrapper.check self.outPath;
    };
}
