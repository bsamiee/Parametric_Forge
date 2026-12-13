{
  aspects,
  config,
  lib,
  self,
  ...
}:
let
  inherit (lib) mkOption types;

  # --- [TREEFMT] ------------------------------------------------------------------------

  defaultExcludes = [
    "*.lock"
    "*.diff"
    "*.patch"
  ]
  ++
    lib.concatMap
      (f: [
        f
        "**/${f}"
      ])
      [
        "package-lock.json"
        "pnpm-lock.yaml"
        "go.mod"
        "go.sum"
        ".envrc"
        ".gitattributes"
        ".gitignore"
        ".gitmodules"
        ".hgignore"
        ".svnignore"
        "LICENSE"
      ];
  mkTreefmt =
    pkgs:
    {
      statixDisabled ? [ ],
      enableDefaultExcludes ? true,
      enableRustfmt ? false,
      rustfmtEdition ? "2024",
      excludes ? [ ],
      extraRuntimeInputs ? [ ],
      extraFormatters ? { },
      extraSettings ? { },
    }:
    let
      statixToml = (pkgs.formats.toml { }).generate "statix.toml" { disabled = statixDisabled; };
      statixDir = pkgs.linkFarm "statix-config" [
        {
          name = "statix.toml";
          path = statixToml;
        }
      ];
      statixFix = pkgs.writeShellApplication {
        name = "statix-fix";
        runtimeInputs = [ pkgs.statix ];
        text = ''
          for file; do
            statix fix --config ${lib.escapeShellArg "${statixDir}/statix.toml"} "$file"
          done
        '';
      };
    in
    pkgs.treefmt.withConfig {
      runtimeInputs = [
        pkgs.deadnix
        statixFix
        pkgs.nixf-diagnose
        pkgs.nixfmt
        (pkgs.local.ruff or pkgs.ruff)
        (pkgs.local.tombi or pkgs.tombi)
        pkgs.stylua
        (pkgs.local.oxfmt or pkgs.oxfmt)
      ]
      ++ lib.optional enableRustfmt pkgs.rustfmt
      ++ extraRuntimeInputs;
      settings = {
        on-unmatched = "fatal";
        tree-root-file = "flake.nix";
        excludes = lib.optionals enableDefaultExcludes defaultExcludes ++ excludes;
        formatter = {
          deadnix = {
            command = "deadnix";
            options = [ "--edit" ];
            includes = [ "*.nix" ];
            priority = -15;
          };
          statix = {
            command = "statix-fix";
            includes = [ "*.nix" ];
            priority = -10;
          };
          nixf-diagnose = {
            command = "nixf-diagnose";
            options = [ "--auto-fix" ];
            includes = [ "*.nix" ];
            priority = -5;
          };
          nixfmt = {
            command = "nixfmt";
            includes = [ "*.nix" ];
          };
          ruff-check = {
            command = "ruff";
            options = [
              "check"
              "--fix-only"
              "--no-cache"
            ];
            stdin-options = [
              "check"
              "--fix-only"
              "--quiet"
              "--no-cache"
              "--stdin-filename"
              "$path"
              "-"
            ];
            includes = [
              "*.py"
              "*.pyi"
            ];
            priority = -5;
          };
          ruff-format = {
            command = "ruff";
            options = [
              "format"
              "--no-cache"
            ];
            stdin-options = [
              "format"
              "--no-cache"
              "--stdin-filename"
              "$path"
              "-"
            ];
            includes = [
              "*.py"
              "*.pyi"
            ];
          };
          tombi = {
            command = "tombi";
            options = [
              "format"
              "--offline"
            ];
            includes = [ "*.toml" ];
          };
          stylua = {
            command = "stylua";
            includes = [ "*.lua" ];
          };
          oxfmt = {
            command = "oxfmt";
            includes = [
              "*.cjs"
              "*.css"
              "*.graphql"
              "*.hbs"
              "*.html"
              "*.js"
              "*.json"
              "*.json5"
              "*.jsonc"
              "*.jsx"
              "*.md"
              "*.mdx"
              "*.mjs"
              "*.mustache"
              "*.scss"
              "*.ts"
              "*.tsx"
              "*.vue"
              "*.yaml"
              "*.yml"
            ];
          };
        }
        // lib.optionalAttrs enableRustfmt {
          rustfmt = {
            command = "rustfmt";
            options = [
              "--config"
              "skip_children=true"
              "--edition"
              rustfmtEdition
            ];
            includes = [ "*.rs" ];
          };
        }
        // extraFormatters;
      }
      // extraSettings;
    };

  # --- [FLAKE_MODULES] ------------------------------------------------------------------

  defaultFlakeModule =
    top@{ inputs, ... }:
    let
      inherit (config) systems;
      lockFile = top.self.outPath + "/flake.lock";
      issues = lib.filterAttrs (_: errors: errors != [ ]) (checkFlakeLock {
        inherit lockFile;
      });
    in
    {
      key = "platform:flakeModules.default";
      imports = [
        config.flake.flakeModules.envs
        formatterFlakeModule
      ];
      options.devEnvs.allowUnfree = mkOption {
        type = types.bool;
        default = false;
      };
      config.systems = lib.mkDefault systems;
      config.perSystem =
        { pkgs, system, ... }:
        {
          _module.args.pkgs = lib.mkDefault (
            import inputs.nixpkgs {
              inherit system;
              overlays = [ self.overlays.default ];
              config = { inherit (top.config.devEnvs) allowUnfree; };
            }
          );
          checks = lib.optionalAttrs (builtins.pathExists lockFile) {
            flake-lock = lib.mkDefault (
              assert lib.assertMsg (issues == { }) "flake.lock hygiene failed: ${builtins.toJSON issues}";
              pkgs.writeText "flake-lock-ok" "ok\n"
            );
          };
        };
    };

  formatterFlakeModule =
    top@{ flake-parts-lib, ... }:
    {
      key = "platform:flakeModules.formatter";
      options.perSystem = flake-parts-lib.mkPerSystemOption (
        { config, pkgs, ... }:
        let
          cfg = config.treefmtConfig;
          enableCheck = cfg.enableCheck or true;
          checkSrc = cfg.checkSrc or top.self.outPath;
          check =
            if lib.isFunction (config.formatter.check or null) then config.formatter.check else wrapper.check;
          wrapper = self.lib.mkTreefmt pkgs (
            removeAttrs cfg [
              "enableCheck"
              "checkSrc"
            ]
          );
        in
        {
          options.treefmtConfig = mkOption {
            type = types.attrsOf types.anything;
            default = { };
          };
          config = {
            formatter = lib.mkDefault wrapper;
            checks = lib.mkIf enableCheck {
              treefmt = lib.mkDefault (check checkSrc);
            };
          };
        }
      );
    };

  # --- [TEMPLATES] ----------------------------------------------------------------------

  welcomeTexts = {
    default = "Update platform input URL in flake.nix, run `nix flake lock`, then `flakenv allow`.";
    rust-polyglot = "Edit devEnvs.slices and devEnvs.shells in flake.nix, then run `nix flake check`.";
  };
  templates =
    builtins.readDir ../_templates
    |> lib.filterAttrs (_: type: type == "directory")
    |> lib.mapAttrs (
      name: _:
      let
        path = ../_templates + "/${name}";
      in
      {
        inherit path;
        inherit (import (path + "/flake.nix")) description;
      }
      // lib.optionalAttrs (welcomeTexts ? ${name}) { welcomeText = welcomeTexts.${name}; }
    );

  # --- [LOCK_HYGIENE] -------------------------------------------------------------------

  checkFlakeLock =
    {
      lockFile,
      allowedExtraNixpkgs ? [ "llm-agents" ],
      bannedInputs ? [
        "flake-compat"
        "opnix"
        "pyproject-build-systems"
        "treefmt-nix"
      ],
      allowedTypes ? [
        "git"
        "github"
        "gitlab"
        "sourcehut"
        "tarball"
      ],
    }:
    let
      lock = lib.importJSON lockFile;
      inherit (lock) nodes root;
      inputAt = node: input: (nodes.${node}.inputs or { }).${input} or null;
      resolve =
        aliases: target:
        if builtins.isString target then
          target
        else if builtins.isList target then
          lib.foldl' (
            node: input:
            let
              edge = [
                node
                input
              ];
            in
            if node == null || lib.elem edge aliases then
              null
            else
              resolve (aliases ++ [ edge ]) (inputAt node input)
          ) root target
        else
          null;
      targetOf = resolve [ ];
      reachable =
        builtins.genericClosure {
          startSet = [ { key = root; } ];
          operator =
            { key }:
            lib.attrValues (nodes.${key}.inputs or { })
            |> map targetOf
            |> lib.filter (node: node != null)
            |> map (key: {
              inherit key;
            });
        }
        |> map (x: x.key);
      sourceKeyByType = {
        github =
          node:
          "github:${lib.toLower node.locked.owner}/${lib.toLower node.locked.repo}"
          + lib.optionalString (node.original ? ref) "/${node.original.ref}"
          + lib.optionalString (node.locked ? dir) "?dir=${node.locked.dir}";
        tarball = node: "tarball:${node.original.url or node.locked.url}";
      };
      nodeSourceKey =
        node:
        (sourceKeyByType.${node.locked.type} or (
          n:
          "${n.locked.type}:${
            builtins.toJSON (
              removeAttrs n.locked [
                "lastModified"
                "narHash"
                "rev"
              ]
            )
          }"
        )
        )
          node;
      isGithubNixpkgs =
        node:
        node.locked.type == "github"
        && lib.toLower (node.locked.owner or "") == "nixos"
        && lib.toLower (node.locked.repo or "") == "nixpkgs";
      isNixpkgsNode =
        node:
        isGithubNixpkgs node
        || (
          node.locked.type == "tarball"
          && builtins.match ".*nixos\\.org/(channels|releases/nixpkgs)/.*" (node.locked.url or "") != null
        );
      isTrustedNixpkgs =
        node:
        isGithubNixpkgs node
        || (
          node.locked.type == "tarball"
          && lib.hasPrefix "https://releases.nixos.org/nixpkgs/" (node.locked.url or "")
        );
      nonRootLocked = lib.filterAttrs (n: node: n != root && node ? locked) nodes;
      rootNixpkgs = targetOf (inputAt root "nixpkgs");
      extraNixpkgsNodes =
        map (
          owner: targetOf (inputAt (lib.defaultTo owner (targetOf (inputAt root owner))) "nixpkgs")
        ) allowedExtraNixpkgs
        |> lib.filter (node: node != null && node != rootNixpkgs);
      dupKeys =
        removeAttrs nonRootLocked extraNixpkgsNodes
        |> lib.mapAttrsToList (_: nodeSourceKey)
        |> lib.groupBy lib.id
        |> lib.filterAttrs (_: g: builtins.length g > 1)
        |> lib.attrNames;
    in
    {
      badVersion = lib.optional ((lock.version or 0) != 7) "expected lock version 7";
      unreachableNodes = lib.subtractLists reachable (lib.attrNames nodes);
      impureNodes =
        nonRootLocked
        |> lib.filterAttrs (
          _: node:
          !lib.elem (node.locked.type or "") allowedTypes
          || (node.original.type or "") == "indirect"
          || node.locked ? path
          || lib.hasPrefix "file://" (node.locked.url or "")
        )
        |> lib.attrNames;
      duplicateSources = dupKeys;
      extraNixpkgs =
        nonRootLocked
        |> lib.filterAttrs (
          n: node: isNixpkgsNode node && n != rootNixpkgs && !lib.elem n extraNixpkgsNodes
        )
        |> lib.attrNames;
      untrustedNixpkgs =
        nonRootLocked
        |> lib.filterAttrs (
          n: node: (lib.hasPrefix "nixpkgs" n || isNixpkgsNode node) && !isTrustedNixpkgs node
        )
        |> lib.attrNames;
      bannedInputs = lib.filter (
        name:
        nodes ? ${name}
        || lib.any (
          node:
          let
            target = targetOf (inputAt node name);
          in
          target != null && target != root
        ) (lib.attrNames nodes)
      ) bannedInputs;
    };

  # --- [CI_SYSTEMS] ---------------------------------------------------------------------

  # Grouped lazily from flake-level local.hosts metadata without forcing OS configs at key enumeration
  ciSystems =
    config.local.hosts
    |> lib.filterAttrs (_: h: h.class == "darwin" || h.class == "nixos")
    |> lib.mapAttrsToList (
      name: host: {
        inherit name;
        inherit (host) system class;
      }
    )
    |> lib.groupBy (r: r.system)
    |> lib.mapAttrs (
      _: rows:
      lib.listToAttrs (
        map (
          r:
          lib.nameValuePair r.name (
            if r.class == "darwin" then
              self.darwinConfigurations.${r.name}.system
            else
              self.nixosConfigurations.${r.name}.config.system.build.toplevel
          )
        ) rows
      )
    );
in
{
  # --- [OPTIONS] ------------------------------------------------------------------------

  options.flake = {
    darwinConfigurations = mkOption {
      type = types.lazyAttrsOf types.raw;
      default = { };
    };
    templates = mkOption {
      type = types.lazyAttrsOf types.raw;
      default = { };
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake = {
    inherit templates;
    lib = {
      inherit checkFlakeLock ciSystems mkTreefmt;
    };
    flakeModules = {
      formatter = formatterFlakeModule;
      default = defaultFlakeModule;
    };
  };

  # Hides internal flake.modules and exposes top-level-keyed aspects (bypassing unkeyed nixosModules apply wrapper)
  config.processedFlake = (removeAttrs config.flake [ "modules" ]) // {
    nixosModules = aspects.nixos or { };
    darwinModules = aspects.darwin or { };
    homeModules = lib.filterAttrs (name: _: !lib.hasPrefix "role-" name) (aspects.homeManager or { });
  };
}
