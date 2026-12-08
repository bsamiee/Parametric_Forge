{
  config,
  lib,
  localPackageNames,
  pythonFor,
  self,
  ...
}:
let
  inherit (config.local) manifest network;

  # --- [SOURCES] ------------------------------------------------------------------------

  root = ../..;
  srcOf =
    filesets:
    lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.unions filesets;
    };
  withExt = ext: lib.fileset.fileFilter (f: f.hasExt ext) root;
  nixSources = srcOf [ (withExt "nix") ];
  pySources = srcOf [
    (withExt "py")
    ../../ruff.toml
    ../../ty.toml
  ];
  repoPaths =
    lib.fileset.toList root |> map (p: lib.path.removePrefix root p |> lib.removePrefix "./");

  # --- [ASSERTIONS] ---------------------------------------------------------------------

  duplicates =
    xs:
    xs
    |> lib.groupBy lib.id
    |> lib.filterAttrs (_: g: builtins.length g > 1)
    |> lib.attrNames;
  expectEmpty = expr: {
    inherit expr;
    expected = if builtins.isAttrs expr then lib.mapAttrs (_: _: [ ]) expr else [ ];
  };

  # --- [ACTIVATION_SCRIPTS] -------------------------------------------------------------

  hmEvalOf =
    cfg: cfg.options.home-manager.users.valueMeta.attrs.${cfg.config.local.host.user}.configuration;
  isLocalDef = d: lib.hasPrefix (toString self) (builtins.unsafeDiscardStringContext d.file);
  localDefs = opt: lib.filter isLocalDef opt.definitionsWithLocations;
  activationScripts =
    host: cfg:
    let
      hmActivation = (hmEvalOf cfg).options.home.activation;
      darwinTexts =
        removeAttrs cfg.options.system.activationScripts.valueMeta.attrs [ "script" ]
        |> lib.mapAttrs (_: a: a.configuration.options.text)
        |> (texts: texts // { checks = cfg.options.system.checks.text; })
        |> lib.mapAttrs (
          _: opt: localDefs opt |> map (d: builtins.unsafeDiscardStringContext d.value) |> lib.concatLines
        )
        |> lib.filterAttrs (_: text: text != "");
      hmEntries =
        (lib.modules.mergeDefinitions hmActivation.loc hmActivation.type (localDefs hmActivation))
        .optionalValue.value or { };
    in
    {
      full = [
        (builtins.toFile "${host}-activate.sh" (
          builtins.unsafeDiscardStringContext cfg.config.system.activationScripts.script.text
        ))
      ];
      local =
        lib.mapAttrsToList (
          name: text: builtins.toFile "${host}-darwin-${name}.sh" "# shellcheck shell=bash\n${text}"
        ) darwinTexts
        ++ lib.mapAttrsToList (
          name: entry:
          builtins.toFile "${host}-hm-${name}.sh" ''
            # shellcheck shell=bash
            run() { :; }
            verboseEcho() { :; }
            DRY_RUN=""
            : "$DRY_RUN"
            ${builtins.unsafeDiscardStringContext entry.data}
          ''
        ) hmEntries
        ++ lib.optional (cfg.config.system.build ? nixStoreMount) (
          builtins.toFile "${host}-nix-store-mount.sh" cfg.config.system.build.nixStoreMount.text
        );
    };
in
{
  perSystem =
    {
      localDrvs,
      localPackages,
      pkgs,
      self',
      ...
    }:
    let

      # --- [INVARIANTS] -----------------------------------------------------------------

      darwinCfg = lib.head (lib.attrValues self.darwinConfigurations);
      hmEval = hmEvalOf darwinCfg;
      hmCfg = hmEval.config;
      invariantTests =
        let
          localNames = lib.attrNames localPackages;
          checkDrvs = pred: localDrvs |> lib.filterAttrs (_: pred) |> lib.attrNames;
          appVals = lib.attrValues hmCfg.local.applications;
          sourceNames = lib.attrNames manifest.sources;
          pinNames = lib.attrNames manifest.pins;
        in
        {
          testChordsCollisions =
            let
              inherit (hmEval._module.args) chords;
              bindArgs = lib.concatMap (n: n.bind._args or [ ]);
              weztermWord = lib.listToAttrs (map (m: lib.nameValuePair m.wez m.word) chords.modVocab);
              # WezTerm consumes its keys before Zellij in every mode, so they share each mode's key space
              weztermKeys = map (
                r: "${lib.concatMapStringsSep " " (m: weztermWord.${m}) (lib.splitString "|" r.mods)} ${r.key}"
              ) chords.wezterm.rows;
              canonicalKey =
                key:
                let
                  parts = builtins.split "[[:space:]]+" key |> lib.filter (x: builtins.isString x && x != "");
                  bare = lib.last parts;
                  shifted = builtins.match "[A-Z]" bare != null;
                  mods = lib.init parts |> map lib.toLower;
                  keyName = if lib.toLower bare == "del" then "delete" else lib.toLower bare;
                in
                lib.concatStringsSep " " (
                  lib.sort builtins.lessThan (lib.unique (mods ++ lib.optional shifted "shift")) ++ [ keyName ]
                );
              entryKeysFor =
                mode:
                chords.zellij.entryBinds
                |> lib.filter (n: !lib.elem mode n.shared_except._args)
                |> lib.concatMap (n: bindArgs n.shared_except._children);
              explicitKeys =
                mode:
                if mode == "normal" then
                  bindArgs chords.zellij.normalBinds
                else
                  lib.concatMap (r: r.keys or [ ]) hmCfg.local.zellij.modes.${mode}.rows;
              # Shared Enter/Esc is a fallback for modes without an explicit rename or search action
              keysFor =
                mode:
                weztermKeys
                ++ lib.optionals (mode != "locked") (bindArgs chords.zellij.layerBinds)
                ++ entryKeysFor mode
                ++ explicitKeys mode;
            in
            expectEmpty {
              karabiner = duplicates (
                map (r: (builtins.head r.manipulators).from.key_code) chords.karabiner.rules
              );
              zellij = lib.concatMap (
                mode: duplicates (map canonicalKey (keysFor mode)) |> map (k: "${mode}: ${k}")
              ) ([ "normal" ] ++ lib.attrNames hmCfg.local.zellij.modes);
            };
          testApplicationsUniqueness = expectEmpty {
            ids = appVals |> map (a: a.id) |> duplicates;
            extensions = appVals |> lib.concatMap (a: a.extensions) |> duplicates;
            schemes = appVals |> lib.concatMap (a: a.schemes) |> duplicates;
            bins = appVals |> lib.concatMap (a: lib.attrNames a.bins) |> duplicates;
          };
          testPinBijectivity = expectEmpty {
            sourcesNotInPins = lib.subtractLists pinNames sourceNames;
            pinsNotInSources = lib.subtractLists sourceNames pinNames;
          };
          testZellijTileParity =
            let
              crates = [
                "zellij-tile"
                "zellij-utils"
              ];
            in
            {
              expr =
                (lib.importTOML ../../packages/zellij-statusbar/Cargo.lock).package
                |> lib.filter (p: lib.elem p.name crates)
                |> lib.groupBy (p: p.name)
                |> lib.mapAttrs (_: ps: lib.uniqueStrings (map (p: p.version) ps));
              expected = lib.genAttrs crates (_: [ pkgs.local.zellij-unwrapped.version ]);
            };
          testRustToolchainParity = {
            expr = (lib.importTOML ../../packages/zellij-statusbar/rust-toolchain.toml).toolchain.channel;
            expected = pkgs.rustc.version;
          };
          testPythonParity =
            let
              inherit (pythonFor pkgs) pythonVersion;
            in
            {
              expr = {
                ruff = (lib.importTOML ../../ruff.toml).target-version;
                ty = (lib.importTOML ../../ty.toml).environment.python-version;
              };
              expected = {
                ruff = "py${lib.replaceStrings [ "." ] [ "" ] pythonVersion}";
                ty = pythonVersion;
              };
            };
          testCiParity =
            let
              ciValues =
                file: key:
                lib.splitString "\n" (builtins.readFile file)
                |> map (builtins.match "[[:space:]]*${key}[[:space:]]*[:=][[:space:]]+(.+)")
                |> lib.filter (match: match != null)
                |> map lib.head;
            in
            {
              expr = {
                niks3Url = ciValues ../../.github/workflows/build-cache.yml "NIKS3_URL";
                installerVersion = ciValues ../../.github/actions/setup-nix/action.yml "installer-version";
                extraExperimentalFeatures =
                  ciValues ../../.github/actions/setup-nix/action.yml "extra-experimental-features"
                  |> lib.concatMap (lib.splitString " ")
                  |> lib.sort builtins.lessThan;
                http3 = ciValues ../../.github/actions/setup-nix/action.yml "http3";
              };
              expected = {
                niks3Url = [ "https://${network.caches.private.host}" ];
                installerVersion = [ darwinCfg.config.nix.package.version ];
                extraExperimentalFeatures =
                  lib.subtractLists [ "nix-command" "flakes" ] darwinCfg.config.nix.settings.experimental-features
                  |> lib.sort builtins.lessThan;
                http3 = [ (lib.boolToString darwinCfg.config.nix.settings.http3) ];
              };
            };
          testLocalPackageHygiene = expectEmpty {
            pkgCollisions = lib.intersectLists (lib.attrNames manifest.packages) localPackageNames;
            leakedUpdateScripts = lib.filter (
              n: (pkgs.local.${n}.passthru.updateScript or null) != null
            ) localNames;
            noChroot = checkDrvs (p: p.__noChroot or false);
            missingDescription = checkDrvs (p: (p.meta.description or "") == "");
            missingLicense = checkDrvs (
              p:
              lib.elem (p.meta.license or null) [
                null
                [ ]
              ]
            );
            downgrades = lib.filter (
              n:
              pkgs ? ${n}
              && pkgs.${n} ? version
              && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.${n}
              && lib.versionOlder pkgs.local.${n}.version pkgs.${n}.version
            ) localNames;
          };
          testRepoStructure = expectEmpty {
            unexpectedRootDirs =
              repoPaths
              |> map (lib.splitString "/")
              |> lib.filter (segs: lib.length segs > 1 && !(lib.hasPrefix "." (lib.head segs)))
              |> map lib.head
              |> lib.uniqueStrings
              |> lib.subtractLists [
                "modules"
                "packages"
              ];
            defaultNix = lib.filter (p: baseNameOf p == "default.nix") repoPaths;
            tooDeep = lib.filter (p: builtins.length (lib.splitString "/" p) > 5) repoPaths;
            singleChildDirs =
              repoPaths
              |> lib.filter (p: lib.hasPrefix "modules/" p || lib.hasPrefix "packages/" p)
              |> lib.concatMap (
                p:
                let
                  segs = lib.splitString "/" p;
                in
                builtins.genList (i: {
                  dir = lib.concatStringsSep "/" (lib.take (i + 1) segs);
                  child = builtins.elemAt segs (i + 1);
                }) (builtins.length segs - 1)
              )
              |> lib.groupBy (x: x.dir)
              |> lib.filterAttrs (
                dir: items:
                dir != "packages/zellij-statusbar/.cargo"
                && builtins.length (lib.unique (map (x: x.child) items)) == 1
              )
              |> lib.attrNames;
          };
          testToolCommandUniqueness = expectEmpty (
            manifest.tools
            |> lib.attrValues
            |> lib.concatMap lib.attrValues
            |> lib.concatMap (r: (r.commands or [ ]) ++ lib.attrNames (r.launchers or { }))
            |> duplicates
          );
        };

      # --- [CHECKS] ---------------------------------------------------------------------

      mkCheck =
        name: nativeBuildInputs: cmd:
        pkgs.runCommandLocal name
          { nativeBuildInputs = nativeBuildInputs ++ [ pkgs.writableTmpDirAsHomeHook ]; }
          ''
            ${cmd}
            touch "$out"
          '';
      scripts =
        lib.mapAttrsToList activationScripts self.darwinConfigurations
        |> lib.zipAttrsWith (_: lib.concatLists);
    in
    {

      # --- [OUTPUTS] --------------------------------------------------------------------

      checks = {
        nix-lint =
          mkCheck "nix-lint"
            [
              pkgs.statix
              pkgs.deadnix
            ]
            ''
              statix check --config ${../../statix.toml} ${nixSources}
              deadnix --warn-used-underscore --fail ${nixSources}
            '';
        actions-lint =
          mkCheck "actions-lint"
            [
              pkgs.jactionlint
              pkgs.zizmor
              pkgs.jq
            ]
            ''
              mkdir -p "$TMPDIR/work/.git"
              ln -s ${srcOf [ ../../.github ]}/.github "$TMPDIR/work/.github"
              (cd "$TMPDIR/work" && jactionlint --profile pedantic --strict-exit --no-online --shellcheck=${lib.getExe pkgs.shellcheck})
              zizmor --offline --min-severity medium "$TMPDIR/work/.github"
              jq -L "$TMPDIR/work/.github" -n 'include "cache"; include "pins"; empty'
              jq -L "$TMPDIR/work/.github" -ne 'include "cache";
                {chains:[{name:"linux",packages:[
                  {name:"hit",outputs:["/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-hit"]},
                  {name:"miss",outputs:["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-miss"]}
                ]}],
                 hosts:[{name:"vps",outputs:["/nix/store/cccccccccccccccccccccccccccccccc-vps"]}]}
                | (exists_request == {keys:["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.narinfo","bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.narinfo","cccccccccccccccccccccccccccccccc.narinfo"]})
                  and (misses({exists:["aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.narinfo"]}; "") ==
                    {cached:1,total:3,chains:[{name:"linux",packages:[{name:"miss",outputs:["/nix/store/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-miss"]}]}],
                     hosts:[{name:"vps",outputs:["/nix/store/cccccccccccccccccccccccccccccccc-vps"]}]})
                  and (misses({exists:[]}; "vps") | .chains == [] and (.hosts | map(.name)) == ["vps"])'
            '';
        python-lint =
          let
            blenderTarget = (lib.importTOML ../../ruff.toml).per-file-target-version."**/blender/*.py";
            blenderVersion = lib.concatStringsSep "." (builtins.match "py([0-9])([0-9]+)" blenderTarget);
          in
          mkCheck "python-lint"
            [
              pkgs.ruff
              pkgs.ty
            ]
            ''
              cd ${pySources}
              ruff check --no-cache
              ty check --exclude modules/home/apps/blender
              ty check --python-version ${lib.escapeShellArg blenderVersion} --python-platform darwin modules/home/apps/blender
            '';
        # StyLua wraps Lua at the .editorconfig line length, so luacheck reads the same value
        luacheck =
          let
            maxLineLength = lib.head (
              builtins.match ".*max_line_length = ([0-9]+).*" (builtins.readFile ../../.editorconfig)
            );
          in
          mkCheck "luacheck" [ pkgs.luajitPackages.luacheck ] ''
            luacheck --std lua54 --max-line-length ${maxLineLength} ${srcOf [ (withExt "lua") ]}
          '';
        # tombi resolves the target paths Cargo.toml names, so its source includes the Rust files
        tombi = mkCheck "tombi" [ pkgs.tombi ] ''
          tombi lint --offline ${
            srcOf [
              (withExt "toml")
              (withExt "rs")
            ]
          }
        '';
        invariants = builtins.seq (lib.debug.throwTestFailures {
          description = "flake invariants";
          failures = lib.debug.runTests invariantTests;
        }) (pkgs.writeText "invariants" (lib.concatLines (lib.attrNames invariantTests)));
        eval = pkgs.writeText "eval.json" (
          builtins.toJSON {
            hosts = lib.mapAttrs (
              _: cfg: builtins.unsafeDiscardStringContext cfg.config.system.build.toplevel.drvPath
            ) (self.darwinConfigurations // self.nixosConfigurations);
            inherit (self.lib.drvPaths) probes;
          }
        );
        zellij-statusbar = pkgs.local.zellij-statusbar.tests.check;
        # flake check evaluates app programs without building them, so writeShellApplication's shellcheck runs here
        apps = pkgs.writeText "apps" (lib.concatMapAttrsStringSep "\n" (_: app: app.program) self'.apps);
        activation-scripts = mkCheck "activation-scripts" [ pkgs.shellcheck ] ''
          for script in ${lib.escapeShellArgs (scripts.full ++ scripts.local)}; do bash -n "$script"; done
          shellcheck --enable=${
            lib.concatStringsSep "," [
              "avoid-negated-conditions"
              "avoid-nullary-conditions"
              "check-unassigned-uppercase"
              "deprecate-which"
              "quote-safe-variables"
              "require-double-brackets"
              "useless-use-of-cat"
            ]
          } ${lib.escapeShellArgs scripts.local}
        '';
      };
    };
}
