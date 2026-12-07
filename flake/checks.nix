{ lib, self, ... }:
let
  toSrc =
    fileset:
    lib.fileset.toSource {
      root = ../.;
      inherit fileset;
    };
  relPath = p: lib.path.removePrefix ../. p |> lib.removePrefix "./";
  filesOf =
    ext: dir: extra:
    let
      fs = lib.fileset.fileFilter (f: f.hasExt ext) dir;
      src = [ fs ] ++ extra |> lib.fileset.unions |> toSrc;
    in
    lib.fileset.toList fs |> map (p: "${src}/${relPath p}");
  nixSources = toSrc (lib.fileset.fileFilter (f: f.hasExt "nix") ../.);
  workflowSources = toSrc ../.github;
  luaFiles = filesOf "lua" ../home [ ];
  tomlFiles = filesOf "toml" ../. [ (lib.fileset.maybeMissing ../packages/zellij-statusbar/src) ];

  duplicates =
    xs:
    xs
    |> lib.groupBy lib.id
    |> lib.filterAttrs (_: g: builtins.length g > 1)
    |> lib.attrNames;
  walk =
    f: x:
    f x
    ++ lib.concatMap (walk f) (
      if builtins.isAttrs x then
        builtins.attrValues x
      else if builtins.isList x then
        x
      else
        [ ]
    );
  expectEmpty = expr: {
    inherit expr;
    expected = if builtins.isAttrs expr then lib.mapAttrs (_: _: [ ]) expr else [ ];
  };

  pow24 =
    x:
    let
      x2 = x * x;
    in
    x2 * builtins.foldl' (g: _: (4.0 * g + x2 / (g * g * g * g)) / 5.0) 0.5 (builtins.genList (_: 0) 8);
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

  flattenDef =
    prio: val:
    if builtins.isString val then
      [
        {
          inherit prio;
          text = builtins.unsafeDiscardStringContext val;
        }
      ]
    else
      let
        type = if builtins.isString (val._type or null) then val._type else "";
        byType = {
          "if" = lib.optionals val.condition (flattenDef prio val.content);
          override = flattenDef prio val.content;
          order = flattenDef val.priority val.content;
          merge = lib.concatMap (flattenDef prio) val.contents;
        };
      in
      byType.${type} or [ ];
  assemblePieces =
    midPrio: pieces:
    let
      needMid =
        lib.any (p: p.prio < midPrio) pieces
        && lib.any (p: p.prio > midPrio) pieces
        && !(lib.any (p: p.prio == midPrio) pieces);
    in
    (
      pieces
      ++ lib.optional needMid {
        prio = midPrio;
        text = ":";
      }
    )
    |> lib.sort (a: b: a.prio < b.prio)
    |> lib.concatMapStringsSep "\n" (p: p.text);
  collectActivationData =
    val:
    if !builtins.isAttrs val then
      [ ]
    else if builtins.isString (val.data or null) then
      [ (builtins.unsafeDiscardStringContext val.data) ]
    else
      let
        type = if builtins.isString (val._type or null) then val._type else "";
        byType = {
          "if" = lib.optionals val.condition (collectActivationData val.content);
          override = collectActivationData val.content;
          merge = lib.concatMap collectActivationData val.contents;
        };
      in
      byType.${type} or (lib.concatMap collectActivationData (builtins.attrValues val));
in
{
  perSystem =
    {
      config,
      pkgs,
      system,
      ...
    }:
    let
      darwinCfg = self.darwinConfigurations.macbook;
      hmEval =
        darwinCfg.options.home-manager.users.valueMeta.attrs.${darwinCfg.config.system.primaryUser}.configuration;
      hmCfg = hmEval.config;
      selfPrefix = toString self;
      isLocalDef = d: lib.hasPrefix selfPrefix (builtins.unsafeDiscardStringContext d.file);
      shellcheckEnable = lib.concatStringsSep "," config.treefmt.programs.shellcheck.extra-checks;
      mkCheck =
        name: nativeBuildInputs: cmd:
        pkgs.runCommandLocal name { inherit nativeBuildInputs; } ''
          ${cmd}
          touch "$out"
        '';

      # --- [ACTIVATION_SCRIPTS]
      extractHook =
        midPrio: defs:
        defs
        |> lib.filter isLocalDef
        |> lib.concatMap (d: flattenDef 1000 d.value)
        |> (pieces: if pieces == [ ] then null else assemblePieces midPrio pieces);
      darwinActFiles =
        darwinCfg.options.system.activationScripts.valueMeta.attrs
        |> lib.filterAttrs (name: _: name != "script")
        |> lib.mapAttrs (_: a: extractHook 1000 a.configuration.options.text.definitionsWithLocations)
        |> (
          a: a // { checks = extractHook 1500 darwinCfg.options.system.checks.text.definitionsWithLocations; }
        )
        |> lib.filterAttrs (_: t: t != null)
        |> lib.mapAttrsToList (
          name: t: builtins.toFile "darwin-act-${name}.sh" "# shellcheck shell=bash\n${t}\n"
        );
      hmActFiles =
        hmEval.options.home.activation.definitionsWithLocations
        |> lib.filter isLocalDef
        |> lib.imap0 (
          idx: d:
          let
            slug =
              builtins.unsafeDiscardStringContext d.file
              |> lib.removePrefix "${selfPrefix}/"
              |> lib.replaceStrings [ "/" "." ] [ "-" "-" ];
          in
          collectActivationData d.value
          |> lib.imap0 (
            j: body:
            builtins.toFile "hm-act-${toString idx}-${toString j}-${slug}.sh" ''
              # shellcheck shell=bash
              run() { :; }
              verboseEcho() { :; }
              DRY_RUN=""
              : "$DRY_RUN"
              ${body}
            ''
          )
        )
        |> lib.flatten;
      activateFull = builtins.toFile "activate-full.sh" (
        builtins.unsafeDiscardStringContext darwinCfg.config.system.activationScripts.script.text
      );
      mountScript =
        let
          preText = darwinCfg.config.system.activationScripts.preActivation.text;
          m = builtins.match ".*(/nix/store/[a-z0-9]+-nix-store-mount).*" preText;
          mountCtx =
            builtins.getContext preText |> lib.filterAttrs (k: _: lib.hasSuffix "-nix-store-mount.drv" k);
        in
        assert m != null && mountCtx != { };
        builtins.appendContext (builtins.head m) mountCtx;

      # --- [INVARIANTS]
      invariantTests =
        let
          manifest = import ../overlays/manifest.nix;
          inherit (manifest) generatedPins;
          tomlPinNames = builtins.readFile ../.config/nvfetcher.toml |> fromTOML |> builtins.attrNames;
          genPinNames = builtins.attrNames generatedPins;
          localDirNames =
            lib.filesystem.packagesFromDirectoryRecursive {
              callPackage = _: _: null;
              directory = ../packages;
            }
            |> builtins.attrNames;
          localDrvs = lib.filterAttrs (_: lib.isDerivation) pkgs.local;
          checkDrvs = pred: localDrvs |> lib.filterAttrs (_: pred) |> lib.attrNames;
          allRepoRelPaths = lib.fileset.toList ../. |> map relPath;
          inherit (hmEval._module.args) chords;
          inherit (hmCfg.local) applications theme;
          appVals = lib.attrValues applications;

          releasesRaw = builtins.readFile ../overlays/releases.nix;
          urlToPin = lib.mapAttrs' (k: v: lib.nameValuePair v.src.url k) generatedPins;
          usedPins =
            (
              walk (
                x:
                if builtins.isAttrs x && builtins.isString (x.pin or null) then
                  [ x.pin ]
                else if builtins.isString x then
                  let
                    m = builtins.match "([A-Za-z0-9_-]+)==.*" x;
                  in
                  lib.optional (urlToPin ? ${x}) urlToPin.${x} ++ lib.optional (m != null) (builtins.head m)
                else
                  [ ]
              ) { inherit (manifest) packages extensions; }
              ++ (
                builtins.readFile ../overlays/manifest.nix + "\n" + releasesRaw
                |> builtins.split "generatedPins\\.(\"[^\"]+\"|[A-Za-z0-9_-]+)"
                |> lib.filter builtins.isList
                |> map (m: builtins.head m |> lib.removePrefix "\"" |> lib.removeSuffix "\"")
              )
              ++ lib.optionals (lib.hasInfix "google-cloud-sdk-\${track}" releasesRaw) [
                "google-cloud-sdk-alpha"
                "google-cloud-sdk-beta"
                "google-cloud-sdk-preview"
              ]
            )
            |> lib.unique;

          bindArgs = lib.concatMap (n: if n ? bind then n.bind._args else [ ]);
          manifestPkgNames = builtins.attrNames manifest.packages;
          flakePkgNames = builtins.attrNames self.packages.${system};
          ciDag =
            let
              matches =
                builtins.readFile ../.github/workflows/build-cache.yml
                |> builtins.split "dag_json='(\\[[^']*])'"
                |> lib.filter builtins.isList;
            in
            assert builtins.length matches == 1;
            builtins.head matches |> builtins.head |> builtins.fromJSON;
          ciDagPackages = lib.concatMap (c: c.packages) ciDag;
          ciChainPos =
            ciDag
            |> lib.concatMap (
              c:
              lib.imap0 (
                idx: p:
                lib.nameValuePair p {
                  inherit (c) name;
                  inherit idx;
                }
              ) c.packages
            )
            |> builtins.listToAttrs;
          localPkgDeps =
            name:
            let
              file = ../packages + "/${name}.nix";
            in
            (if builtins.pathExists file then file else ../packages + "/${name}/package.nix")
            |> import
            |> builtins.functionArgs
            |> builtins.attrNames
            |> lib.filter (a: a != name && self.packages.${system} ? ${a});
          caskFiles =
            builtins.readDir ../darwin/Casks
            |> lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".rb" n)
            |> lib.attrNames
            |> map (lib.removeSuffix ".rb");
          declaredLocalCasks =
            darwinCfg.config.homebrew.casks
            |> map (c: c.name)
            |> lib.filter (lib.hasPrefix "local/casks/")
            |> map (lib.removePrefix "local/casks/");
          roleColor =
            p: lib.attrByPath (lib.splitString "." p) (throw "missing theme role: ${p}") theme.roles;
          wcagPairs = [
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
          ];
        in
        {
          testChordsCollisions = expectEmpty {
            karabiner = duplicates (
              map (r: (builtins.head r.manipulators).from.key_code) chords.karabiner.rules
            );
            wezterm = duplicates (map (r: "${r.mods}+${r.key}") chords.wezterm.rows);
            zellijHyper = duplicates (
              bindArgs chords.zellij.hyperBinds
              ++ lib.concatMap (n: bindArgs (n.shared_except._children or [ ])) chords.zellij.entryBinds
            );
            zellijSuper = duplicates (bindArgs chords.zellij.superBinds);
            zellijNormal = duplicates (bindArgs chords.zellij.normalBinds);
          };
          testApplicationsUniqueness = expectEmpty {
            ids = appVals |> map (a: a.id) |> duplicates;
            extensions = appVals |> lib.concatMap (a: a.extensions) |> duplicates;
            schemes = appVals |> lib.concatMap (a: a.schemes) |> duplicates;
          };
          testPinBijectivity = expectEmpty {
            tomlNotInGen = lib.subtractLists genPinNames tomlPinNames;
            genNotInToml = lib.subtractLists tomlPinNames genPinNames;
            orphansInGen = lib.subtractLists usedPins genPinNames;
            missingFromGen = lib.subtractLists genPinNames usedPins;
          };
          testLocalPackageHygiene = expectEmpty {
            pkgCollisions = lib.intersectLists manifestPkgNames localDirNames;
            missingFromLocal = lib.filter (n: !(pkgs.local ? ${n})) manifestPkgNames;
            leakedUpdateScripts = lib.filter (
              n: (pkgs.local.${n}.passthru ? nixUpdate) && (pkgs.local.${n}.passthru.updateScript or null) != null
            ) localDirNames;
            noChroot = checkDrvs (p: p.__noChroot or false);
            missingDescription = checkDrvs (p: (p.meta.description or "") == "");
            missingLicense = checkDrvs (p: (p.meta.license or null) == null);
            downgrades = lib.filter (
              n:
              let
                v = pkgs.local.${n}.version or null;
              in
              (pkgs ? ${n} && pkgs.${n} ? version)
              && v != null
              && builtins.match "[0-9a-f]{40}" v == null
              && !(lib.versionAtLeast v pkgs.${n}.version)
            ) localDirNames;
          };
          testRepoStructure = expectEmpty {
            defaultNix = lib.filter (p: baseNameOf p == "default.nix") allRepoRelPaths;
            generatedNix = lib.optional (builtins.elem "overlays/generated.nix" allRepoRelPaths) "overlays/generated.nix";
            tooDeep = lib.filter (
              p: !(lib.hasPrefix ".github/" p) && builtins.length (lib.splitString "/" p) > 4
            ) allRepoRelPaths;
            legacyOptions =
              lib.concatMap
                (
                  ns:
                  lib.optional (darwinCfg.options ? ${ns}) "darwin.${ns}"
                  ++ lib.optional (hmEval.options ? ${ns}) "hm.${ns}"
                )
                [
                  "forge"
                  "workstation"
                  "rasm"
                ];
          };
          testExtensionCliUniqueness = expectEmpty (
            manifest.extensions
            |> lib.attrValues
            |> lib.concatMap (g: lib.attrValues (g.rows or { }))
            |> lib.concatMap (r: (r.commands or [ ]) ++ builtins.attrNames (r.launchers or { }))
            |> duplicates
          );
          testCiMatrixAndCasksParity = expectEmpty {
            missingFromCi = lib.subtractLists ciDagPackages flakePkgNames;
            extraInCi = lib.subtractLists flakePkgNames ciDagPackages;
            dupInCi = duplicates ciDagPackages;
            dupCiChains = duplicates (map (c: c.name) ciDag);
            badCiChainDeps = lib.concatMap (
              p:
              lib.concatMap (
                d:
                lib.optional (
                  ciChainPos.${p}.name != ciChainPos.${d}.name || ciChainPos.${d}.idx >= ciChainPos.${p}.idx
                ) "${p}->${d}"
              ) (localPkgDeps p)
            ) localDirNames;
            undeclaredCasks = lib.subtractLists declaredLocalCasks caskFiles;
            missingCaskFiles = lib.subtractLists caskFiles declaredLocalCasks;
          };
          testLaunchdLabelUniqueness = expectEmpty (
            (
              (
                hmCfg.launchd.agents
                |> lib.attrValues
                |> lib.filter (a: a.enable)
                |> map (a: a.config.Label or null)
              )
              ++ (
                lib.attrValues darwinCfg.config.launchd.user.agents
                ++ lib.attrValues darwinCfg.config.launchd.daemons
                |> map (a: a.serviceConfig.Label or null)
              )
            )
            |> lib.filter (l: l != null)
            |> duplicates
          );
          testThemeWcagContrast = expectEmpty (
            wcagPairs
            |> lib.filter (
              pair:
              let
                p = lib.splitString "/" pair;
              in
              contrastRatio (roleColor (builtins.elemAt p 0)) (roleColor (builtins.elemAt p 1)) < 4.5
            )
          );
        };
    in
    {
      checks = {
        darwin-eval = pkgs.writeText "darwin-eval" (
          self.darwinConfigurations
          |> lib.mapAttrsToList (
            name: cfg: "${name}=${builtins.unsafeDiscardStringContext cfg.system.drvPath}\n"
          )
          |> lib.concatStrings
        );
        statix = mkCheck "statix" [ pkgs.statix ] "statix check ${nixSources}";
        deadnix-underscore = mkCheck "deadnix-underscore" [
          pkgs.deadnix
        ] "deadnix --warn-used-underscore --fail ${nixSources}";
        luacheck = mkCheck "luacheck" [ pkgs.luajitPackages.luacheck ] (
          assert luaFiles != [ ];
          "luacheck --std lua54 --max-line-length 150 ${lib.escapeShellArgs luaFiles}"
        );
        tombi = mkCheck "tombi" [ pkgs.tombi ] (
          assert tomlFiles != [ ];
          ''HOME="$TMPDIR" tombi lint --offline ${lib.escapeShellArgs tomlFiles}''
        );
        activation-scripts = mkCheck "activation-scripts" [ pkgs.bash pkgs.shellcheck ] ''
          set -euo pipefail
          scripts=(${lib.escapeShellArgs (darwinActFiles ++ hmActFiles)})
          bash -n ${activateFull}
          for s in "''${scripts[@]}"; do bash -n "$s"; done
          shellcheck -s bash --enable=${shellcheckEnable} "''${scripts[@]}"
          sh -n ${mountScript}
          shellcheck -s sh ${mountScript}
        '';
        invariants =
          builtins.seq
            (lib.debug.throwTestFailures {
              description = "flake invariants";
              failures = lib.debug.runTests invariantTests;
            })
            (
              pkgs.writeText "invariants" (lib.concatStringsSep "\n" (builtins.attrNames invariantTests) + "\n")
            );
        jactionlint = mkCheck "jactionlint" [ pkgs.jactionlint ] ''
          mkdir -p "$TMPDIR/work/.git"
          ln -s ${workflowSources}/.github "$TMPDIR/work/.github"
          cd "$TMPDIR/work"
          jactionlint --profile default --strict-exit --no-online --shellcheck=${lib.getExe pkgs.shellcheck}
        '';
        zizmor = mkCheck "zizmor" [
          pkgs.zizmor
        ] "zizmor --offline --min-severity medium ${workflowSources}/.github";
        zellij-statusbar = pkgs.local.zellij-statusbar.tests.check;
      };
    };
}
