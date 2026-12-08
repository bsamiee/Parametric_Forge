{
  config,
  lib,
  localPackageNames,
  pythonFor,
  self,
  ...
}:
let
  inherit (config.local) manifest network hosts;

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

  # --- [CONTRAST] -----------------------------------------------------------------------

  pow24 =
    x:
    let
      x2 = x * x;
    in
    x2 * builtins.foldl' (g: _: (4.0 * g + x2 / (g * g * g * g)) / 5.0) 1.0 (builtins.genList (_: 0) 8);
  srgbLut = builtins.genList (
    i:
    let
      s = i / 255.0;
    in
    if s <= 0.04045 then s / 12.92 else pow24 ((s + 0.055) / 1.055)
  ) 256;
  contrastRatio =
    a: b:
    let
      lum =
        c:
        0.2126 * builtins.elemAt srgbLut c.r
        + 0.7152 * builtins.elemAt srgbLut c.g
        + 0.0722 * builtins.elemAt srgbLut c.b;
      la = lum a;
      lb = lum b;
    in
    (lib.max la lb + 0.05) / (lib.min la lb + 0.05);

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
          inherit (hmCfg.local) applications theme;
          appVals = lib.attrValues applications;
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
            in
            expectEmpty {
              karabiner = duplicates (
                map (r: (builtins.head r.manipulators).from.key_code) chords.karabiner.rules
              );
              zellijLayers = duplicates (
                weztermKeys
                ++ bindArgs chords.zellij.layerBinds
                ++ lib.concatMap (n: bindArgs n.shared_except._children) chords.zellij.entryBinds
              );
              zellijNormal = duplicates (weztermKeys ++ bindArgs chords.zellij.normalBinds);
              zellijModes =
                hmCfg.local.zellij.modes
                |> lib.mapAttrsToList (
                  mode: m:
                  duplicates (weztermKeys ++ lib.concatMap (r: r.keys or [ ]) m.rows) |> map (k: "${mode}: ${k}")
                )
                |> lib.concatLists;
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
          testZellijTileParity = {
            expr =
              (lib.importTOML ../../packages/zellij-statusbar/Cargo.lock).package
              |> lib.filter (
                p:
                lib.elem p.name [
                  "zellij-tile"
                  "zellij-utils"
                ]
              )
              |> map (p: p.version)
              |> lib.unique;
            expected = [ pkgs.local.zellij-unwrapped.version ];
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
                |> map (builtins.match "[[:space:]]*${key}: (.+)")
                |> lib.filter (match: match != null)
                |> map lib.head;
            in
            {
              expr = {
                niks3Url = ciValues ../../.github/workflows/build-cache.yml "NIKS3_URL";
                installerVersion = ciValues ../../.github/actions/setup-nix/action.yml "installer-version";
              };
              expected = {
                niks3Url = [ "https://${network.caches.private.host}" ];
                installerVersion = [ darwinCfg.config.nix.package.version ];
              };
            };
          testLocalPackageHygiene = expectEmpty {
            pkgCollisions = lib.intersectLists (lib.attrNames manifest.packages) localPackageNames;
            leakedUpdateScripts = lib.filter (
              n: (pkgs.local.${n}.passthru ? nixUpdate) && (pkgs.local.${n}.passthru.updateScript or null) != null
            ) localNames;
            noChroot = checkDrvs (p: p.__noChroot or false);
            missingDescription = checkDrvs (p: (p.meta.description or "") == "");
            missingLicense = checkDrvs (p: (p.meta.license or null) == null);
            downgrades = lib.filter (
              n:
              pkgs ? ${n}
              && pkgs.${n} ? version
              && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.${n}
              && lib.versionOlder pkgs.local.${n}.version pkgs.${n}.version
            ) localNames;
          };
          testRepoStructure = expectEmpty {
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
          testFleetInvariants = expectEmpty {
            dupNixStoreUuid =
              hosts
              |> lib.attrValues
              |> map (h: h.nixStoreUuid)
              |> lib.filter (u: u != null)
              |> duplicates;
            dupVmSshPort =
              hosts
              |> lib.attrValues
              |> lib.filter (h: h.vm.sshPort != null)
              |> map (h: toString h.vm.sshPort)
              |> duplicates;
          };
          testToolCommandUniqueness = expectEmpty (
            manifest.tools
            |> lib.attrValues
            |> lib.concatMap lib.attrValues
            |> lib.concatMap (r: (r.commands or [ ]) ++ lib.attrNames (r.launchers or { }))
            |> duplicates
          );
          testLaunchdLabelUniqueness = expectEmpty (
            (
              hmCfg.launchd.agents
              |> lib.attrValues
              |> lib.filter (a: a.enable)
              |> map (a: a.config.Label)
            )
            ++ (
              lib.attrValues darwinCfg.config.launchd.user.agents
              ++ lib.attrValues darwinCfg.config.launchd.daemons
              |> map (a: a.serviceConfig.Label)
            )
            |> duplicates
          );
          testThemeWcagContrast = expectEmpty (
            lib.filter
              (
                pair:
                lib.splitString "/" pair
                |> map (role: lib.getAttrFromPath (lib.splitString "." role) theme.roles)
                |> (colors: contrastRatio (lib.head colors) (lib.last colors) < 4.5)
              )
              (
                [
                  "text.primary/surface.base"
                  "text.primary/surface.surface"
                  "text.primary/surface.raised"
                  "text.primary/surface.overlay"
                  "text.primary/surface.selected"
                  "text.subtle/surface.base"
                  "text.subtle/surface.surface"
                  "text.muted/surface.base"
                  "text.inverse/accent.primary"
                  "text.inverse/accent.secondary"
                  "text.inverse/focus.active"
                ]
                ++ map (token: "syntax.${token}/surface.base") (lib.attrNames theme.roles.syntax)
              )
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
            '';
        python-lint =
          mkCheck "python-lint"
            [
              pkgs.ruff
              pkgs.ty
            ]
            ''
              cd ${pySources}
              ruff check --no-cache
              ty check
            '';
        luacheck = mkCheck "luacheck" [ pkgs.luajitPackages.luacheck ] ''
          luacheck --std lua54 --max-line-length 150 ${srcOf [ (withExt "lua") ]}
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
