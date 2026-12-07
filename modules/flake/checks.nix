{
  config,
  lib,
  options,
  self,
  ...
}:
let
  inherit (config.local) manifest hosts users;
  inherit (config.local.lib)
    localPackageNames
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
                    user = lib.head (lib.attrNames users);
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
    ext: extra:
    let
      fs = lib.fileset.fileFilter (f: f.hasExt ext) ../..;
      src = [ fs ] ++ extra |> lib.fileset.unions |> toSrc;
    in
    lib.fileset.toList fs |> map (p: "${src}/${relPath p}");
  nixSources = toSrc (lib.fileset.fileFilter (f: f.hasExt "nix") ../..);
  actionsSources = toSrc (
    lib.fileset.fileFilter (f: f.hasExt "yml" || f.hasExt "yaml" || f.hasExt "jq") ../../.github
  );
  luaFiles = filesOf "lua" [ ];
  pyFiles = filesOf "py" [ ];
  tomlFiles = filesOf "toml" [ ../../packages/zellij-statusbar/src/main.rs ];
  repoPaths = lib.fileset.toList ../.. |> map relPath;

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
        ++ lib.optional (cfg.config.local.host.nixStoreUuid != null) (
          let
            preText = cfg.config.system.activationScripts.preActivation.text;
          in
          builtins.appendContext (lib.head (
            builtins.match ".*(/nix/store/[a-z0-9]+-nix-store-mount).*" preText
          )) (builtins.getContext preText |> lib.filterAttrs (k: _: lib.hasSuffix "-nix-store-mount.drv" k))
        );
    };
in
{
  perSystem =
    { config, pkgs, ... }:
    let
      # --- [EVALUATIONS] ----------------------------------------------------------------
      darwinCfg = lib.head (lib.attrValues self.darwinConfigurations);
      hmEval = hmEvalOf darwinCfg;
      hmCfg = hmEval.config;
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

      # --- [INVARIANTS] -----------------------------------------------------------------
      invariantTests =
        let
          isAvail = isAvailable pkgs.stdenv.hostPlatform;
          localDrvs = lib.filterAttrs (_: p: lib.isDerivation p && isAvail p) pkgs.local;
          availLocalDirNames = lib.filter (n: isAvail pkgs.local.${n}) localPackageNames;
          checkDrvs = pred: localDrvs |> lib.filterAttrs (_: pred) |> lib.attrNames;
          inherit (hmEval._module.args) chords;
          inherit (hmCfg.local) applications theme;
          appVals = lib.attrValues applications;
          bindArgs = lib.concatMap (n: n.bind._args or [ ]);
          sourceNames = lib.attrNames manifest.sources;
          pinNames = lib.attrNames manifest.pins;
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
            expr =
              (fromTOML (builtins.readFile ../../packages/zellij-statusbar/Cargo.toml)).dependencies.zellij-tile;
            expected = pkgs.local.zellij-unwrapped.version;
          };
          testLocalPackageHygiene = expectEmpty {
            pkgCollisions = lib.intersectLists (lib.attrNames manifest.packages) localPackageNames;
            leakedUpdateScripts = lib.filter (
              n: (pkgs.local.${n}.passthru ? nixUpdate) && (pkgs.local.${n}.passthru.updateScript or null) != null
            ) availLocalDirNames;
            noChroot = checkDrvs (p: p.__noChroot or false);
            missingDescription = checkDrvs (p: (p.meta.description or "") == "");
            missingLicense = checkDrvs (p: (p.meta.license or null) == null);
            downgrades = lib.filter (
              n:
              pkgs ? ${n}
              && pkgs.${n} ? version
              && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.${n}
              && builtins.match "[0-9a-f]{40}" pkgs.local.${n}.version == null
              && lib.versionOlder pkgs.local.${n}.version pkgs.${n}.version
            ) availLocalDirNames;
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
                !(lib.elem dir [
                  "packages/zellij-statusbar/.cargo"
                  "packages/zellij-statusbar/tests"
                ])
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
              |> lib.filter (h: h.kind == "nixos-vm")
              |> map (h: toString h.vm.sshPort)
              |> duplicates;
          };
          testExtensionCliUniqueness = expectEmpty (
            manifest.extensions
            |> lib.attrValues
            |> lib.concatMap (g: lib.attrValues g.rows)
            |> lib.concatMap (r: (r.commands or [ ]) ++ lib.attrNames (r.launchers or { }))
            |> duplicates
          );
          testCaskParity = expectEmpty {
            undeclaredCasks = lib.subtractLists declaredLocalCasks caskFiles;
            missingCaskFiles = lib.subtractLists caskFiles declaredLocalCasks;
          };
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
              mkdir -p "$TMPDIR/work/.git"
              ln -s ${actionsSources}/.github "$TMPDIR/work/.github"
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
              ruff check --no-cache ${lib.escapeShellArgs (lib.remove "format" config.treefmt.settings.formatter.ruff-format.options)} --select E,F,W,I,B,UP,SIM,PERF,RUF --config 'lint.isort.force-sort-within-sections = true' ${lib.escapeShellArgs pyFiles}
              ty check --python-version 3.15 --python-platform all --error-on-warning ${lib.escapeShellArgs pyFiles}
            '';
        luacheck = mkCheck "luacheck" [ pkgs.luajitPackages.luacheck ] ''
          luacheck --std lua54 --max-line-length 150 ${lib.escapeShellArgs luaFiles}
        '';
        tombi = mkCheck "tombi" [ pkgs.tombi ] ''
          tombi lint --offline ${lib.escapeShellArgs tomlFiles}
        '';
        invariants = builtins.seq (lib.debug.throwTestFailures {
          description = "flake invariants";
          failures = lib.debug.runTests invariantTests;
        }) (pkgs.writeText "invariants" (lib.concatLines (lib.attrNames invariantTests)));
        eval = pkgs.writeText "eval" (
          lib.mapAttrs (_: cfg: cfg.config.system.build.toplevel.drvPath) (
            self.darwinConfigurations // self.nixosConfigurations
          )
          // probeDrvPaths
          |> lib.mapAttrsToList (name: drv: "${name}=${builtins.unsafeDiscardStringContext drv}\n")
          |> lib.concatStrings
        );
        zellij-statusbar = pkgs.local.zellij-statusbar.tests.check;
      }
      // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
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
