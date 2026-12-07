{
  config,
  lib,
  options,
  self,
  ...
}:
let
  flakeCfg = config;
  inherit (flakeCfg.local) manifest;
  inherit (flakeCfg.local.lib)
    localPackageNames
    localPkgDeps
    isAvailable
    mkHost
    mkDeployNode
    ;

  # --- [FLEET_PROBES] -------------------------------------------------------------------
  probeHosts =
    (lib.evalModules {
      modules = [
        {
          options.hosts = lib.mkOption { inherit (options.local.hosts) type; };
          config.hosts =
            lib.mapAttrs
              (
                _: probe:
                lib.mkMerge [
                  probe
                  {
                    user = lib.head (lib.attrNames flakeCfg.local.users);
                    os = [
                      {
                        system.stateVersion = "26.11";
                        fileSystems."/" = {
                          device = "/dev/disk/by-label/nixos";
                          fsType = "ext4";
                        };
                        boot.loader.grub.enable = false;
                      }
                    ];
                    hm = [ { home.stateVersion = "26.11"; } ];
                  }
                ]
              )
              {
                vps = {
                  kind = "nixos-vps";
                  system = "x86_64-linux";
                  profile = "server";
                  os = [ { services.tailscale.authKeyFile = "/run/secrets/tailscale-auth-key"; } ];
                };
                parallels = {
                  kind = "nixos-vm";
                  profile = "sandbox";
                  vm.driver = "parallels";
                };
                qemu = {
                  kind = "nixos-vm";
                  profile = "sandbox";
                  vm.driver = "qemu";
                };
              };
        }
      ];
    }).config.hosts;
  probeDrvPaths = lib.concatMapAttrs (
    name: host:
    let
      cfg = mkHost host;
    in
    {
      "probe-${name}" = cfg.config.system.build.toplevel.drvPath;
    }
    // lib.optionalAttrs (host.kind == "nixos-vps") {
      "probe-${name}-deploy" = (mkDeployNode host cfg).profiles.system.path.drvPath;
    }
  ) probeHosts;

  # --- [SOURCES] ------------------------------------------------------------------------
  toSrc =
    fileset:
    lib.fileset.toSource {
      root = ../..;
      inherit fileset;
    };
  relPath = p: lib.path.removePrefix ../.. p |> lib.removePrefix "./";
  filesOf =
    ext: dir: extra:
    let
      fs = lib.fileset.fileFilter (f: f.hasExt ext) dir;
      src = [ fs ] ++ extra |> lib.fileset.unions |> toSrc;
    in
    lib.fileset.toList fs |> map (p: "${src}/${relPath p}");
  nixSources = toSrc (lib.fileset.fileFilter (f: f.hasExt "nix") ../..);
  actionsSources = toSrc (
    lib.fileset.fileFilter (f: f.hasExt "yml" || f.hasExt "yaml" || f.hasExt "jq") ../../.github
  );
  luaFiles = filesOf "lua" ../../modules/home [ ];
  pyFiles = filesOf "py" ../../modules [ ];
  tomlFiles = filesOf "toml" ../.. [
    (lib.fileset.maybeMissing ../../packages/zellij-statusbar/src/main.rs)
  ];
  repoFileset = lib.fileset.difference ../.. (
    lib.fileset.unions (
      map (p: lib.fileset.maybeMissing (../.. + "/${p}")) [
        ".artifacts"
        ".mypy_cache"
        ".ruff_cache"
        "packages/zellij-statusbar/target"
        "result"
      ]
    )
  );
  allRepoRelPaths = lib.fileset.toList repoFileset |> map relPath;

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

  # --- [ACTIVATION_PIECES] --------------------------------------------------------------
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
    { pkgs, ... }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;

      # --- [EVALUATIONS] ----------------------------------------------------------------
      darwinCfg = lib.head (lib.attrValues self.darwinConfigurations);
      hmEval =
        darwinCfg.options.home-manager.users.valueMeta.attrs.${darwinCfg.config.system.primaryUser}.configuration;
      hmCfg = hmEval.config;
      selfPrefix = toString self;
      isLocalDef = d: lib.hasPrefix selfPrefix (builtins.unsafeDiscardStringContext d.file);
      shellcheckEnable = lib.concatStringsSep "," [
        "avoid-negated-conditions"
        "avoid-nullary-conditions"
        "check-unassigned-uppercase"
        "deprecate-which"
        "quote-safe-variables"
        "require-double-brackets"
        "useless-use-of-cat"
      ];
      mkCheck =
        name: nativeBuildInputs: cmd:
        pkgs.runCommandLocal name { inherit nativeBuildInputs; } ''
          ${cmd}
          touch "$out"
        '';

      # --- [ACTIVATION_SCRIPTS] ---------------------------------------------------------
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
              |> lib.splitString ","
              |> builtins.head
              |> lib.removePrefix "${selfPrefix}/"
              |> lib.replaceStrings [ "/" "." " " ] [ "-" "-" "-" ];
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

      # --- [INVARIANTS] -----------------------------------------------------------------
      invariantTests =
        let
          sourceNames = builtins.attrNames manifest.sources;
          pinNames = builtins.attrNames manifest.pins;
          isAvail = isAvailable pkgs.stdenv.hostPlatform;
          localDrvs = lib.filterAttrs (_: p: lib.isDerivation p && isAvail p) pkgs.local;
          availLocalDirNames = lib.filter (n: isAvail pkgs.local.${n}) localPackageNames;
          checkDrvs = pred: localDrvs |> lib.filterAttrs (_: pred) |> lib.attrNames;
          inherit (hmEval._module.args) chords;
          inherit (hmCfg.local) applications theme;
          appVals = lib.attrValues applications;

          bindArgs = lib.concatMap (n: if n ? bind then n.bind._args else [ ]);
          manifestPkgNames = builtins.attrNames manifest.packages;
          caskFiles =
            builtins.readDir ../../modules/darwin/Casks
            |> lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix ".rb" n)
            |> lib.attrNames
            |> map (lib.removeSuffix ".rb");
          declaredLocalCasks =
            darwinCfg.config.homebrew.casks
            |> map (c: c.name)
            |> lib.filter (lib.hasPrefix "local/casks/")
            |> map (lib.removePrefix "local/casks/");
          nixTreePaths = lib.filter (
            p: lib.hasPrefix "modules/" p || lib.hasPrefix "packages/" p
          ) allRepoRelPaths;
          dirChildPairs = lib.concatMap (
            p:
            let
              segs = lib.splitString "/" p;
              n = builtins.length segs;
            in
            builtins.genList (i: {
              dir = lib.concatStringsSep "/" (lib.take (i + 1) segs);
              child = builtins.elemAt segs (i + 1);
            }) (n - 1)
          ) nixTreePaths;
          singleChildDirs =
            dirChildPairs
            |> lib.groupBy (x: x.dir)
            |> lib.filterAttrs (
              dir: items:
              !(lib.elem dir [
                "packages/zellij-statusbar/.cargo"
                "packages/zellij-statusbar/tests"
              ])
              && builtins.length (lib.unique (map (x: x.child) items)) == 1
            )
            |> builtins.attrNames;
          cargoToml = fromTOML (builtins.readFile ../../packages/zellij-statusbar/Cargo.toml);
          zellijTileDep = cargoToml.dependencies.zellij-tile;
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
            sourcesNotInPins = lib.subtractLists pinNames sourceNames;
            pinsNotInSources = lib.subtractLists sourceNames pinNames;
          };
          testZellijTileParity = {
            expr = if builtins.isAttrs zellijTileDep then zellijTileDep.version else zellijTileDep;
            expected = pkgs.local.zellij-unwrapped.version;
          };
          testLocalPackageHygiene = expectEmpty {
            pkgCollisions = lib.intersectLists manifestPkgNames localPackageNames;
            missingFromLocal = lib.filter (n: !(pkgs.local ? ${n})) manifestPkgNames;
            leakedUpdateScripts = lib.filter (
              n: (pkgs.local.${n}.passthru ? nixUpdate) && (pkgs.local.${n}.passthru.updateScript or null) != null
            ) availLocalDirNames;
            noChroot = checkDrvs (p: p.__noChroot or false);
            missingDescription = checkDrvs (p: (p.meta.description or "") == "");
            missingLicense = checkDrvs (p: (p.meta.license or null) == null);
            downgrades = lib.filter (
              n:
              let
                v = pkgs.local.${n}.version or null;
              in
              (pkgs ? ${n} && pkgs.${n} ? version && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.${n})
              && v != null
              && builtins.match "[0-9a-f]{40}" v == null
              && !(lib.versionAtLeast v pkgs.${n}.version)
            ) availLocalDirNames;
          };
          testRepoStructure = expectEmpty {
            defaultNix = lib.filter (p: baseNameOf p == "default.nix") allRepoRelPaths;
            tooDeep = lib.filter (p: builtins.length (lib.splitString "/" p) > 5) allRepoRelPaths;
            inherit singleChildDirs;
            legacyOptions =
              lib.concatMap
                (
                  ns:
                  lib.optional (darwinCfg.options ? ${ns}) "darwin.${ns}"
                  ++ lib.optional (hmEval.options ? ${ns}) "hm.${ns}"
                  ++ lib.concatMap (
                    name: lib.optional (self.nixosConfigurations.${name}.options ? ${ns}) "nixos.${name}.${ns}"
                  ) (builtins.attrNames self.nixosConfigurations)
                )
                [
                  "forge"
                  "workstation"
                  "rasm"
                ];
          };
          testFleetInvariants =
            let
              inherit (flakeCfg.local) hosts;
              ciChains = flakeCfg.flake.lib.ciPlan.chains;
              ciPkgPairs = lib.concatMap (c: map (p: "${c.system}:${p.name}") c.packages) ciChains;
              badCiOrder = lib.concatMap (
                c:
                let
                  pkgNames = map (p: p.name) c.packages;
                  pos = lib.imap0 (i: name: lib.nameValuePair name i) pkgNames |> builtins.listToAttrs;
                  known = self.packages.${c.system};
                in
                lib.concatMap (
                  name:
                  lib.concatMap (
                    dep: lib.optional (!(pos ? ${dep}) || pos.${dep} >= pos.${name}) "${c.name}:${name}->${dep}"
                  ) (localPkgDeps known name)
                ) pkgNames
              ) ciChains;
            in
            expectEmpty {
              dupNixStoreUuid =
                hosts
                |> lib.attrValues
                |> map (h: h.nixStoreUuid)
                |> lib.filter (u: u != null)
                |> duplicates;
              dupVmSshPort =
                hosts
                |> lib.attrValues
                |> lib.filter (h: h.kind == "nixos-vm")
                |> map (h: toString h.vm.sshPort)
                |> duplicates;
              dupCiPackages = duplicates ciPkgPairs;
              inherit badCiOrder;
            };
          testExtensionCliUniqueness = expectEmpty (
            manifest.extensions
            |> lib.attrValues
            |> lib.concatMap (g: lib.attrValues (g.rows or { }))
            |> lib.concatMap (r: (r.commands or [ ]) ++ builtins.attrNames (r.launchers or { }))
            |> duplicates
          );
          testCaskParity = expectEmpty {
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
      # --- [CHECKS] ---------------------------------------------------------------------
      checks = {
        nix-lint =
          mkCheck "nix-lint"
            [
              pkgs.statix
              pkgs.deadnix
            ]
            ''
              set -euo pipefail
              statix check ${nixSources}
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
              set -euo pipefail
              mkdir -p "$TMPDIR/work/.git"
              ln -s ${actionsSources}/.github "$TMPDIR/work/.github"
              (cd "$TMPDIR/work" && jactionlint --profile pedantic --strict-exit --no-online --shellcheck=${lib.getExe pkgs.shellcheck})
              zizmor --offline --min-severity medium "$TMPDIR/work/.github"
              jq -L "$TMPDIR/work/.github" -n 'include "cache"; include "pins"; include "format"; empty'
            '';
        python-lint =
          mkCheck "python-lint"
            [
              pkgs.ruff
              pkgs.ty
            ]
            (
              assert pyFiles != [ ];
              ''
                set -euo pipefail
                HOME="$TMPDIR" ruff check --isolated --no-cache --target-version py315 --line-length 150 \
                  --select E,F,W,I,B,UP,SIM,PERF,RUF \
                  --config 'lint.isort.force-sort-within-sections = true' \
                  ${lib.escapeShellArgs pyFiles}
                HOME="$TMPDIR" ty check --python-version 3.15 --python-platform all --error-on-warning ${lib.escapeShellArgs pyFiles}
              ''
            );
        luacheck = mkCheck "luacheck" [ pkgs.luajitPackages.luacheck ] (
          assert luaFiles != [ ];
          "luacheck --std lua54 --max-line-length 150 ${lib.escapeShellArgs luaFiles}"
        );
        tombi = mkCheck "tombi" [ pkgs.tombi ] (
          assert tomlFiles != [ ];
          ''HOME="$TMPDIR" tombi lint --offline ${lib.escapeShellArgs tomlFiles}''
        );
        invariants =
          builtins.seq
            (lib.debug.throwTestFailures {
              description = "flake invariants";
              failures = lib.debug.runTests invariantTests;
            })
            (
              pkgs.writeText "invariants" (lib.concatStringsSep "\n" (builtins.attrNames invariantTests) + "\n")
            );
        zellij-statusbar = pkgs.local.zellij-statusbar.tests.check;
      }
      // lib.optionalAttrs isDarwin {
        darwin-eval = pkgs.writeText "darwin-eval" (
          self.darwinConfigurations
          |> lib.mapAttrsToList (
            name: cfg: "${name}=${builtins.unsafeDiscardStringContext cfg.system.drvPath}\n"
          )
          |> lib.concatStrings
        );
        activation-scripts =
          mkCheck "activation-scripts"
            [
              pkgs.bash
              pkgs.shellcheck
            ]
            ''
              set -euo pipefail
              scripts=(${lib.escapeShellArgs (darwinActFiles ++ hmActFiles)})
              bash -n ${activateFull}
              for s in "''${scripts[@]}"; do bash -n "$s"; done
              shellcheck -s bash --enable=${shellcheckEnable} "''${scripts[@]}"
              sh -n ${mountScript}
              shellcheck -s sh ${mountScript}
            '';
      }
      // lib.optionalAttrs isLinux {
        nixos-eval = pkgs.writeText "nixos-eval" (
          lib.mapAttrs (_: cfg: cfg.config.system.build.toplevel.drvPath) self.nixosConfigurations
          // probeDrvPaths
          |> lib.mapAttrsToList (name: drv: "${name}=${builtins.unsafeDiscardStringContext drv}\n")
          |> lib.concatStrings
        );
      };
    };
}
