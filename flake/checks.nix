{ lib, self, ... }:
let
  nixSources = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.fileFilter (file: file.hasExt "nix") ../.;
  };
  hasWorkflows = builtins.pathExists ../.github/workflows;
  workflowSources = lib.fileset.toSource {
    root = ../.;
    fileset = ../.github;
  };
  luaSources = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.fileFilter (file: file.hasExt "lua") ../home;
  };
  tomlSources = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      (lib.fileset.fileFilter (file: file.hasExt "toml") ../.)
      (lib.fileset.maybeMissing ../packages/zellij-statusbar/src)
    ];
  };
  shellcheckEnable = lib.concatStringsSep "," [
    "avoid-negated-conditions"
    "avoid-nullary-conditions"
    "check-unassigned-uppercase"
    "deprecate-which"
    "quote-safe-variables"
    "require-double-brackets"
    "useless-use-of-cat"
  ];
  duplicates =
    xs:
    xs
    |> lib.groupBy (x: x)
    |> lib.filterAttrs (_: group: builtins.length group > 1)
    |> lib.attrNames;
  pow24 =
    x:
    let
      x2 = x * x;
      step = g: (4.0 * g + x2 / (g * g * g * g)) / 5.0;
      r0 = 0.5;
      r1 = step r0;
      r2 = step r1;
      r3 = step r2;
      r4 = step r3;
      r5 = step r4;
      r6 = step r5;
      r7 = step r6;
      r8 = step r7;
    in
    x2 * r8;
  srgbLut = builtins.genList (
    i:
    let
      s = i / 255.0;
    in
    if s <= 0.04045 then s / 12.92 else pow24 ((s + 0.055) / 1.055)
  ) 256;
  relLuminance =
    c:
    0.2126 * builtins.elemAt srgbLut c.r
    + 0.7152 * builtins.elemAt srgbLut c.g
    + 0.0722 * builtins.elemAt srgbLut c.b;
  contrastRatio =
    a: b:
    let
      la = relLuminance a;
      lb = relLuminance b;
      hi = if la > lb then la else lb;
      lo = if la > lb then lb else la;
    in
    (hi + 0.05) / (lo + 0.05);
  flattenDef =
    prio: val:
    if builtins.isString val then
      [
        {
          inherit prio;
          text = builtins.unsafeDiscardStringContext val;
        }
      ]
    else if val._type or null == "override" then
      flattenDef prio val.content
    else if val._type or null == "order" then
      flattenDef val.priority val.content
    else if val._type or null == "merge" then
      lib.concatMap (flattenDef prio) val.contents
    else
      [ ];
  assemblePieces =
    midPrio: pieces:
    let
      hasLow = lib.any (p: p.prio < midPrio) pieces;
      hasMid = lib.any (p: p.prio == midPrio) pieces;
      hasHigh = lib.any (p: p.prio > midPrio) pieces;
      padded =
        pieces
        ++ lib.optional (hasLow && hasHigh && !hasMid) {
          prio = midPrio;
          text = ":";
        };
    in
    padded |> lib.sort (a: b: a.prio < b.prio) |> lib.concatMapStringsSep "\n" (p: p.text);
  collectActivationData =
    val:
    if builtins.isAttrs val then
      if val ? data && builtins.isString val.data then
        [ (builtins.unsafeDiscardStringContext val.data) ]
      else if val._type or null == "if" then
        if val.condition then collectActivationData val.content else [ ]
      else if val._type or null == "override" then
        collectActivationData val.content
      else if val._type or null == "merge" then
        lib.concatMap collectActivationData val.contents
      else
        lib.concatMap collectActivationData (builtins.attrValues val)
    else
      [ ];
in
{
  perSystem =
    { pkgs, system, ... }:
    let
      darwinCfg = self.darwinConfigurations.macbook;
      primaryUser = darwinCfg.config.system.primaryUser;
      hmEval = darwinCfg.options.home-manager.users.valueMeta.attrs.${primaryUser}.configuration;
      hmCfg = hmEval.config;
      hmArgs = hmEval._module.args;
      selfPrefix = toString self;

      # --- [ACTIVATION_SCRIPTS]
      darwinRepoScripts =
        let
          acts = darwinCfg.options.system.activationScripts.valueMeta.attrs;
          extractHook =
            midPrio: defs:
            defs
            |> lib.filter (d: lib.hasPrefix selfPrefix (builtins.unsafeDiscardStringContext d.file))
            |> lib.concatMap (d: flattenDef 1000 d.value)
            |> (pieces: if pieces == [ ] then null else assemblePieces midPrio pieces);
          fromActs =
            acts
            |> lib.filterAttrs (name: _: name != "script")
            |> lib.mapAttrs (_: attr: extractHook 1000 attr.configuration.options.text.definitionsWithLocations)
            |> lib.filterAttrs (_: text: text != null);
          fromChecks = extractHook 1500 darwinCfg.options.system.checks.text.definitionsWithLocations;
        in
        fromActs // lib.optionalAttrs (fromChecks != null) { checks = fromChecks; };

      hmRepoScripts =
        hmEval.options.home.activation.definitionsWithLocations
        |> lib.filter (d: lib.hasPrefix selfPrefix (builtins.unsafeDiscardStringContext d.file))
        |> lib.imap0 (
          idx: d:
          let
            rel = lib.removePrefix "${selfPrefix}/" (builtins.unsafeDiscardStringContext d.file);
            bodies = collectActivationData d.value;
          in
          lib.imap0 (j: body: {
            name = "hm-${toString idx}-${toString j}-${lib.replaceStrings [ "/" "." ] [ "-" "-" ] rel}";
            value = body;
          }) bodies
        )
        |> lib.flatten
        |> lib.listToAttrs;

      # --- [INVARIANTS]
      invariantTests =
        let
          manifest = import ../overlays/manifest.nix;
          generatedPins = builtins.fromJSON (builtins.readFile ../overlays/generated.json);
          nvfetcherToml = fromTOML (builtins.readFile ../.config/nvfetcher.toml);
          localDirNames =
            lib.filesystem.packagesFromDirectoryRecursive {
              callPackage = _: _: null;
              directory = ../packages;
            }
            |> builtins.attrNames;
          inherit (hmArgs) chords;
          applications = hmCfg.local.applications;
          theme = hmCfg.local.theme;

          # Extract all strings/pins referenced in manifest + releases
          collectPins =
            x:
            if builtins.isAttrs x then
              (lib.optional (x ? pin && builtins.isString x.pin) x.pin)
              ++ lib.concatMap collectPins (builtins.attrValues x)
            else if builtins.isList x then
              lib.concatMap collectPins x
            else
              [ ];
          collectStrings =
            x:
            if builtins.isAttrs x then
              lib.concatMap collectStrings (builtins.attrValues x)
            else if builtins.isList x then
              lib.concatMap collectStrings x
            else if builtins.isString x then
              [ x ]
            else
              [ ];
          manifestRaw = builtins.readFile ../overlays/manifest.nix;
          releasesRaw = builtins.readFile ../overlays/releases.nix;
          urlToPin = lib.listToAttrs (
            lib.mapAttrsToList (k: v: {
              name = v.src.url;
              value = k;
            }) generatedPins
          );
          manifestData = {
            inherit (manifest) packages extensions;
          };
          manifestStrings = lib.unique (collectStrings manifestData);
          refsByUrl = lib.concatMap (s: lib.optional (urlToPin ? ${s}) urlToPin.${s}) manifestStrings;
          refsByIdent =
            builtins.split "generatedPins\\.(\"[^\"]+\"|[A-Za-z0-9_-]+)" (manifestRaw + "\n" + releasesRaw)
            |> lib.filter builtins.isList
            |> map (m: lib.removePrefix "\"" (lib.removeSuffix "\"" (builtins.head m)));
          refsByWithPkg =
            manifestStrings
            |> lib.concatMap (
              s:
              let
                m = builtins.match "([A-Za-z0-9_-]+)==.*" s;
              in
              if m != null then [ (builtins.head m) ] else [ ]
            );
          refsByTrack =
            if lib.hasInfix "google-cloud-sdk-\${track}" releasesRaw then
              [
                "google-cloud-sdk-alpha"
                "google-cloud-sdk-beta"
                "google-cloud-sdk-preview"
              ]
            else
              [ ];
          usedPins = lib.unique (
            collectPins manifestData ++ refsByUrl ++ refsByIdent ++ refsByWithPkg ++ refsByTrack
          );
          genPinNames = builtins.attrNames generatedPins;
          tomlPinNames = builtins.attrNames nvfetcherToml;

          # Chords extraction
          karabinerFroms = map (r: (builtins.head r.manipulators).from.key_code) chords.karabiner.rules;
          weztermKeys = map (r: "${r.mods}+${r.key}") chords.wezterm.rows;
          bindArgs = nodes: lib.concatMap (n: if n ? bind then n.bind._args else [ ]) nodes;
          entryBindArgs = lib.concatMap (
            n: bindArgs (n.shared_except._children or [ ])
          ) chords.zellij.entryBinds;

          # Local package hygiene
          manifestPkgNames = builtins.attrNames manifest.packages;
          pkgCollisions = lib.intersectLists manifestPkgNames localDirNames;
          missingFromLocal = lib.filter (name: !(pkgs.local ? ${name})) manifestPkgNames;
          leakedUpdateScripts = lib.filter (
            name:
            let
              p = pkgs.local.${name};
            in
            (p.passthru ? nixUpdate) && (p.passthru ? updateScript) && (p.passthru.updateScript != null)
          ) localDirNames;
          downgrades = lib.filter (
            name:
            let
              loc = pkgs.local.${name};
              locVer = loc.version or null;
              hasUp = pkgs ? ${name} && (pkgs.${name} ? version);
              isCommitPin = locVer != null && builtins.match "[0-9a-f]{40}" locVer != null;
            in
            hasUp && locVer != null && !isCommitPin && !(lib.versionAtLeast locVer pkgs.${name}.version)
          ) localDirNames;

          # Extension CLI uniqueness
          extCmds =
            lib.concatMap
              (
                group:
                lib.concatMap (r: (r.commands or [ ]) ++ builtins.attrNames (r.launchers or { })) (
                  builtins.attrValues (manifest.extensions.${group}.rows or { })
                )
              )
              [
                "npm-tools"
                "dotnet-tools"
                "uv-tools"
              ];

          # CI matrix & local Casks parity
          workflowTokens =
            if hasWorkflows && builtins.pathExists ../.github/workflows/build-cache.yml then
              builtins.readFile ../.github/workflows/build-cache.yml
              |> builtins.split "[^A-Za-z0-9_-]+"
              |> lib.filter (t: builtins.isString t && t != "")
              |> lib.unique
            else
              [ ];
          missingFromCi =
            if workflowTokens == [ ] then
              [ ]
            else
              lib.filter (name: !(lib.elem name workflowTokens)) (builtins.attrNames self.packages.${system});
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

          # Launchd Label uniqueness
          launchdLabels =
            (
              hmCfg.launchd.agents
              |> lib.attrValues
              |> lib.filter (a: a.enable)
              |> map (a: a.config.Label or null)
            )
            ++ (
              darwinCfg.config.launchd.user.agents |> lib.attrValues |> map (a: a.serviceConfig.Label or null)
            )
            ++ (darwinCfg.config.launchd.daemons |> lib.attrValues |> map (d: d.serviceConfig.Label or null))
            |> lib.filter (l: l != null);

          # Theme WCAG 2.1 AA contrast checks
          wcagPairs = [
            {
              name = "text.primary/surface.base";
              fg = theme.roles.text.primary;
              bg = theme.roles.surface.base;
              min = 4.5;
            }
            {
              name = "text.primary/surface.surface";
              fg = theme.roles.text.primary;
              bg = theme.roles.surface.surface;
              min = 4.5;
            }
            {
              name = "text.primary/surface.raised";
              fg = theme.roles.text.primary;
              bg = theme.roles.surface.raised;
              min = 4.5;
            }
            {
              name = "text.primary/surface.overlay";
              fg = theme.roles.text.primary;
              bg = theme.roles.surface.overlay;
              min = 4.5;
            }
            {
              name = "text.primary/surface.selected";
              fg = theme.roles.text.primary;
              bg = theme.roles.surface.selected;
              min = 4.5;
            }
            {
              name = "text.subtle/surface.base";
              fg = theme.roles.text.subtle;
              bg = theme.roles.surface.base;
              min = 4.5;
            }
            {
              name = "text.subtle/surface.surface";
              fg = theme.roles.text.subtle;
              bg = theme.roles.surface.surface;
              min = 4.5;
            }
            {
              name = "text.muted/surface.base";
              fg = theme.roles.text.muted;
              bg = theme.roles.surface.base;
              min = 4.5;
            }
            {
              name = "text.inverse/accent.primary";
              fg = theme.roles.text.inverse;
              bg = theme.roles.accent.primary;
              min = 4.5;
            }
            {
              name = "text.inverse/accent.secondary";
              fg = theme.roles.text.inverse;
              bg = theme.roles.accent.secondary;
              min = 4.5;
            }
            {
              name = "text.inverse/focus.active";
              fg = theme.roles.text.inverse;
              bg = theme.roles.focus.active;
              min = 4.5;
            }
          ];
          failedWcag = lib.filter (p: contrastRatio p.fg p.bg < p.min) wcagPairs;
        in
        {
          testChordsCollisions = {
            expr = {
              karabiner = duplicates karabinerFroms;
              wezterm = duplicates weztermKeys;
              zellijHyper = duplicates (bindArgs chords.zellij.hyperBinds ++ entryBindArgs);
              zellijSuper = duplicates (bindArgs chords.zellij.superBinds);
              zellijNormal = duplicates (bindArgs chords.zellij.normalBinds);
            };
            expected = {
              karabiner = [ ];
              wezterm = [ ];
              zellijHyper = [ ];
              zellijSuper = [ ];
              zellijNormal = [ ];
            };
          };
          testApplicationsUniqueness = {
            expr = {
              ids = duplicates (lib.mapAttrsToList (_: a: a.id) applications);
              extensions = duplicates (lib.concatMap (a: a.extensions) (lib.attrValues applications));
              schemes = duplicates (lib.concatMap (a: a.schemes) (lib.attrValues applications));
            };
            expected = {
              ids = [ ];
              extensions = [ ];
              schemes = [ ];
            };
          };
          testPinBijectivity = {
            expr = {
              tomlNotInGen = lib.subtractLists genPinNames tomlPinNames;
              genNotInToml = lib.subtractLists tomlPinNames genPinNames;
              orphansInGen = lib.subtractLists usedPins genPinNames;
              missingFromGen = lib.subtractLists genPinNames usedPins;
            };
            expected = {
              tomlNotInGen = [ ];
              genNotInToml = [ ];
              orphansInGen = [ ];
              missingFromGen = [ ];
            };
          };
          testLocalPackageHygiene = {
            expr = {
              inherit
                pkgCollisions
                missingFromLocal
                leakedUpdateScripts
                downgrades
                ;
            };
            expected = {
              pkgCollisions = [ ];
              missingFromLocal = [ ];
              leakedUpdateScripts = [ ];
              downgrades = [ ];
            };
          };
          testExtensionCliUniqueness = {
            expr = duplicates extCmds;
            expected = [ ];
          };
          testCiMatrixAndCasksParity = {
            expr = {
              inherit missingFromCi;
              undeclaredCasks = lib.subtractLists declaredLocalCasks caskFiles;
              missingCaskFiles = lib.subtractLists caskFiles declaredLocalCasks;
            };
            expected = {
              missingFromCi = [ ];
              undeclaredCasks = [ ];
              missingCaskFiles = [ ];
            };
          };
          testLaunchdLabelUniqueness = {
            expr = duplicates launchdLabels;
            expected = [ ];
          };
          testThemeWcagContrast = {
            expr = map (p: p.name) failedWcag;
            expected = [ ];
          };
        };
    in
    {
      checks = {
        darwin-eval = pkgs.runCommandLocal "darwin-eval" { } ''
          cat <<'EOF' > "$out"
          ${
            self.darwinConfigurations
            |> lib.mapAttrsToList (
              name: cfg: "${name}=${builtins.unsafeDiscardStringContext cfg.system.drvPath}"
            )
            |> lib.concatStringsSep "\n"
          }
          EOF
        '';

        statix = pkgs.runCommandLocal "statix" { nativeBuildInputs = [ pkgs.statix ]; } ''
          statix check ${nixSources}
          touch "$out"
        '';

        deadnix-underscore =
          pkgs.runCommandLocal "deadnix-underscore" { nativeBuildInputs = [ pkgs.deadnix ]; }
            ''
              deadnix --warn-used-underscore --fail ${nixSources}
              touch "$out"
            '';

        luacheck =
          pkgs.runCommandLocal "luacheck"
            {
              nativeBuildInputs = [
                pkgs.fd
                pkgs.luajitPackages.luacheck
              ];
            }
            ''
              mapfile -d "" -t files < <(fd -H --no-ignore -t f -e lua -0 . ${luaSources})
              if (( ''${#files[@]} )); then
                luacheck --std lua54 --max-line-length 150 "''${files[@]}"
              fi
              touch "$out"
            '';

        tombi =
          pkgs.runCommandLocal "tombi"
            {
              nativeBuildInputs = [
                pkgs.fd
                pkgs.tombi
              ];
            }
            ''
              mapfile -d "" -t files < <(fd -H --no-ignore -t f -e toml -0 . ${tomlSources})
              if (( ''${#files[@]} )); then
                HOME="$TMPDIR" tombi lint --offline "''${files[@]}"
              fi
              touch "$out"
            '';

        activation-scripts =
          pkgs.runCommandLocal "activation-scripts"
            {
              nativeBuildInputs = [
                pkgs.bash
                pkgs.shellcheck
              ];
            }
            ''
              set -euo pipefail
              work=$(mktemp -d)
              trap 'rm -rf "$work"' EXIT

              # Full assembled nix-darwin activate syntax check
              bash -n ${pkgs.writeText "activate-full.sh" (builtins.unsafeDiscardStringContext darwinCfg.config.system.activationScripts.script.text)}

              # Repo-authored Darwin activation scripts + checks wrappers
              ${
                darwinRepoScripts
                |> lib.mapAttrsToList (
                  name: text:
                  let
                    script = pkgs.writeText "darwin-act-${name}.sh" ''
                      # shellcheck shell=bash
                      ${text}
                    '';
                  in
                  ''
                    bash -n ${script}
                    shellcheck -s bash --enable=${shellcheckEnable} ${script}
                  ''
                )
                |> lib.concatStringsSep "\n"
              }

              # Repo-authored Home Manager activation scripts
              ${
                hmRepoScripts
                |> lib.mapAttrsToList (
                  name: text:
                  let
                    script = pkgs.writeText "hm-act-${name}.sh" ''
                      # shellcheck shell=bash
                      run() { :; }
                      verboseEcho() { :; }
                      DRY_RUN=""
                      : "$DRY_RUN"
                      ${text}
                    '';
                  in
                  ''
                    bash -n ${script}
                    shellcheck -s bash --enable=${shellcheckEnable} ${script}
                  ''
                )
                |> lib.concatStringsSep "\n"
              }

              # Boot mount helper (POSIX sh, pre-/nix)
              pre_file=${pkgs.writeText "pre-activation.sh" darwinCfg.config.system.activationScripts.preActivation.text}
              mount_script=$(grep -oE '/nix/store/[a-z0-9]+-nix-store-mount' "$pre_file" | head -n 1)
              sh -n "$mount_script"
              shellcheck -s sh "$mount_script"

              touch "$out"
            '';

        invariants =
          let
            failures = lib.debug.runTests invariantTests;
          in
          builtins.seq (lib.debug.throwTestFailures {
            description = "flake invariants";
            inherit failures;
          }) (pkgs.runCommandLocal "invariants" { } ''touch "$out"'');
      }
      // lib.optionalAttrs hasWorkflows {
        jactionlint =
          pkgs.runCommandLocal "jactionlint"
            {
              nativeBuildInputs = [
                pkgs.jactionlint
                pkgs.shellcheck
              ];
            }
            ''
              work=$(mktemp -d)
              trap 'rm -rf "$work"' EXIT
              mkdir -p "$work/.git"
              ln -s ${workflowSources}/.github "$work/.github"
              cd "$work"
              jactionlint --no-online --shellcheck=${lib.getExe pkgs.shellcheck}
              touch "$out"
            '';

        zizmor = pkgs.runCommandLocal "zizmor" { nativeBuildInputs = [ pkgs.zizmor ]; } ''
          targets=(${workflowSources}/.github/workflows)
          if [[ -d ${workflowSources}/.github/actions ]]; then
            targets+=(${workflowSources}/.github/actions)
          fi
          zizmor --offline "''${targets[@]}"
          touch "$out"
        '';
      }
      //
        lib.optionalAttrs (pkgs.local.zellij-statusbar ? tests && pkgs.local.zellij-statusbar.tests ? check)
          {
            zellij-statusbar = pkgs.local.zellij-statusbar.tests.check;
          };
    };
}
